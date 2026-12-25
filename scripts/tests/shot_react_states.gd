extends "res://scripts/tests/shot_react_cases.gd"
## The cases of test_shot_react_states.gd (round 3, 12-24): who a shot person belongs to, from the hit to the hand-back, and
## what must not happen on the way. Each comes from a finding of the review of round 2 (the ids in brackets) and failed on
## 3daccd03. The measured set (shot_react_cases.gd) stays as it is.

const SMG := "WEAPON_SMG"         ## for the cases that need one badly hurt to go down (a pistol's living stay up: `pistol_up`)
const FACE := Vector3(0, 0, -1)   ## the peds face -Z; a shot from the front goes along +Z

class FakePlayer extends StaticBody3D:
	var seated := false

## The population's own step in place of the measured set's Animator, and the fights' (no PlayerWeapons here).
class World extends Node:
	var s: Node
	var real_pop := false
	func _process(d: float) -> void:
		var pop: PedPopulation = s.pop
		pop.prune_freed()   # (as its own update does)
		if real_pop:
			pop.update(d)
		else:
			for p in pop.peds.duplicate():
				if is_instance_valid(p) and not (p as AmbientPed).state in [PedImpacts.KNOCKED, AmbientPed.DRIVER]:
					(p as AmbientPed).advance(d)
		for p in s.pc.fighters.keys():
			if not is_instance_valid(p):
				s.pc.fighters.erase(p)
				continue
			var f: Dictionary = s.pc.fighters[p]
			f["t"] = float(f["t"]) + d
			match int(f["mode"]):
				PedCombat.Mode.WRITHE:
					s.pc._writhe(p, f, d)
				PedCombat.Mode.DYING:
					s.pc._dying(p, f, d)
				_:
					if p.get_meta("qc_dead", false):
						s.pc.fighters.erase(p)
					else:
						s.pc._fight(p, f, s.target, null, d)

var world: World
var at_x := -560.0
var known := {}

func run() -> int:
	if OS.get_environment("QC_SR_ONLY") != "":
		only = OS.get_environment("QC_SR_ONLY").split(",")
	if not await stage():
		return 0
	anim.queue_free()
	world = World.new()
	world.s = self
	add_child(world)
	pc.player_weapon_override = "WEAPON_PISTOL"
	var i := 0
	for m in get_method_list():
		var n := str(m["name"])
		if n.begins_with("_state_") and want(n.trim_prefix("_state_")):
			i += 1
			var f0 := fails
			seed(9000 + i)
			pc.rng.seed = 40 + i
			await call(n)
			print("%s %s" % ["PASS" if fails == f0 else "BROKEN", n.trim_prefix("_state_")])
			await _clear()
	print("[shot_react_states] %d checks, %d failed" % [checks, fails])
	return fails

func _clear() -> void:
	for p in pop.peds.duplicate():
		if is_instance_valid(p):
			(p as Node).queue_free()
	pop.peds.clear()
	pc.fighters.clear()
	if PedReactions.exists():
		PedReactions.of(self).active.clear()
	RagdollPool.of(self)._shot_queue.clear()
	await ticks(6)

## A place of its own, the camera beside it.
func spot() -> Vector3:
	at_x += 14.0
	var b := Vector3(at_x, 0, 600)
	cam.global_position = b + Vector3(5, 1.7, -3)
	cam.look_at(b + Vector3(0, 0.8, 1))
	target.global_position = b + Vector3(0, 0, -11)
	return b

## One bullet of `dmg` into a bone, along `dir`: the player's own path.
func shoot(p: AmbientPed, dmg: float, bone := "SKEL_Spine3", dir := Vector3(0, 0, 1), weapon := "WEAPON_PISTOL", at := Vector3.INF) -> Dictionary:
	var info: Dictionary = WeaponData.get_info(weapon).duplicate()
	info["damage"] = dmg
	var a := bone_w(p, bone) if at == Vector3.INF else at
	return CombatHits.shoot(shooter, a - dir.normalized() * 4.0, dir.normalized(), info)

func hips(w: Watch) -> float:
	return w.cur[0].y

## Watches for `secs`: [the lowest hips, the highest hips after they had been under 0.45, the hips at the end].
func follow(w: Watch, secs: float, each := Callable()) -> Array:
	var low := 9.0
	var rose := -1.0
	for i in int(secs * 72.0):
		await ticks(1)
		if not is_instance_valid(w.ped):
			break
		var h := hips(w)
		if low < 0.45:
			rose = maxf(rose, h)
		low = minf(low, h)
		if each.is_valid():
			each.call(i)
	return [low, rose, hips(w)]

func sims(p: AmbientPed) -> int:
	return p.skeleton.find_children("*", "PhysicalBoneSimulator3D", false, false).filter(func(n: Node) -> bool: return not n.is_queued_for_deletion() and n.get_child_count() > 0).size()

func calm_skeleton(p: AmbientPed) -> bool:
	return p.skeleton.modifier_callback_mode_process == Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL

## Runs until the ped's ragdoll is in this mode (or for `secs`).
func until_mode(p: AmbientPed, mode: int, secs := 6.0) -> bool:
	for i in int(secs * 72.0):
		var r := rag(p)
		if r != null and r.mode == mode:
			return true
		await ticks(1)
	return false

func until_free(p: AmbientPed, secs := 8.0) -> bool:
	for i in int(secs * 72.0):
		if rag(p) == null:
			return true
		await ticks(1)
	return false

# --- the queue (a second person hit in the step another's ragdoll is built in) ------------------------------------

## [lifetime-1, state-1, numeric-2] one shell into two people: the second dies while it waits for its ragdoll.
func _state_queued_dies() -> void:
	var b := spot()
	var p := ped(b)
	var q := ped(b + Vector3(1.2, 0, 0))
	await ticks(20)
	var w := watch(q)
	await ticks(2)
	shoot(p, 29.0)
	for i in 4:
		shoot(q, 29.0)
	var r := await follow(w, 7.0)
	check(bool(q.get_meta("qc_dead", false)), "queued_dies: four pellets kill it")
	check(float(r[0]) < 0.45, "queued_dies: it goes down (hips %.2f m)" % r[0])
	check(float(r[1]) < 0.6, "queued_dies: the dead stay down (rose to %.2f m)" % r[1])
	check(float(r[2]) < 0.45, "queued_dies: it lies at the end (%.2f m)" % r[2])

## ... by a blast, by fire (no point of impact): one death, one ragdoll at most.
func _state_queued_blast() -> void:
	for how in ["blast", "fire"]:
		var b := spot()
		var p := ped(b)
		var q := ped(b + Vector3(1.2, 0, 0))
		await ticks(20)
		var w := watch(q)
		await ticks(2)
		shoot(p, 29.0)
		shoot(q, 29.0)
		q.set_meta("qc_health", 0.0)
		CombatDeath.kill(q, Vector3(0, 0, 1) if how == "blast" else Vector3.UP, "", "", how == "blast")
		var most := [0]
		var both := [0]
		var r := await follow(w, 6.0, func(_i: int) -> void:
			most[0] = maxi(most[0], sims(q))
			if q.has_node("DeathDriver") and sims(q) > 0:
				both[0] += 1)
		check(most[0] <= 1, "queued_blast %s: one simulator on its skeleton (%d)" % [how, most[0]])
		check(both[0] == 0, "queued_blast %s: not a clip and a ragdoll at once (%d frames)" % [how, both[0]])
		check(float(r[0]) < 0.5 and float(r[1]) < 0.62 and float(r[2]) < 0.5, "queued_blast %s: down and it stays there (low %.2f, rose %.2f, end %.2f)" % [how, r[0], r[1], r[2]])

## [lifetime-4] ... badly hurt while it waits: it falls into the writhe, it does not get up first.
func _state_queued_writhes() -> void:
	var b := spot()
	var p := ped(b)
	var q := ped(b + Vector3(1.2, 0, 0))
	await ticks(20)
	var w := watch(q)
	await ticks(2)
	shoot(p, 29.0)
	for i in 3:
		shoot(q, 29.0, "SKEL_Spine3", Vector3(0, 0, 1), SMG)
	check(pc.is_writhing(q), "queued_writhes: under 140 it writhes")
	var r := await follow(w, 7.0)
	check(float(r[0]) < 0.45, "queued_writhes: it goes down (%.2f m)" % r[0])
	check(float(r[1]) < 0.6, "queued_writhes: and writhes on the ground, never up again (rose to %.2f m)" % r[1])
	check(pc.is_writhing(q) and "writhe" in q.clip, "queued_writhes: the writhe's own clip in the end (%s)" % q.clip)

## Gone (released to the pool of peds) while it waits, or while it falls: nothing is built on it, nobody drives it.
func _state_released() -> void:
	for how in ["queued", "falling", "getting up"]:
		var b := spot()
		var p := ped(b)
		var q := ped(b + Vector3(1.2, 0, 0))
		await ticks(20)
		if how == "queued":
			shoot(p, 1.0)
		shoot(q, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_CARBINERIFLE")
		if how == "falling":
			await ticks(20)
		elif how == "getting up":
			await until_mode(q, PedRagdoll.Mode.GETUP)
			await ticks(15)
		pop.peds.erase(q)
		pop._release(q)
		await ticks(20)
		check(rag(q) == null, "released %s: no ragdoll left on it" % how)
		check(sims(q) == 0 and calm_skeleton(q), "released %s: its skeleton rests (%d simulators, mode %d)" % [how, sims(q), q.skeleton.modifier_callback_mode_process])
		check(not PedReactions.of(self).active.has(q), "released %s: nobody makes it flee in the pool" % how)
		check(q.state != PedImpacts.KNOCKED, "released %s: nobody's (state %d)" % [how, q.state])
		q.queue_free()

# --- shot again ---------------------------------------------------------------------------------------------------

## [lifetime-2, state-7] shot while getting up, from the front: it is not a runner, it does not fly at the shooter.
func _state_shot_getting_up() -> void:
	for i in 3:
		var b := spot()
		var p := ped(b)
		await ticks(20)
		shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_CARBINERIFLE")
		check(await until_mode(p, PedRagdoll.Mode.GETUP), "shot_getting_up: it went down and gets up")
		await ticks(25)
		var w := watch(p)
		await ticks(2)
		var from := w.cur[0]
		shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_PISTOL")
		var ahead := 0.0
		for k in 36:
			await ticks(1)
			ahead = maxf(ahead, (from - w.cur[0]).z)
		check(ahead < 0.35, "shot_getting_up: not thrown forward (%.2f m towards the shooter in 0.5 s)" % ahead)
		var r := rag(p)
		check(r == null or r.brain == null or r.brain.ran0 < 1.0, "shot_getting_up: no runner (%.1f m/s)" % (r.brain.ran0 if r != null and r.brain != null else 0.0))

## [lifetime-3, state-11] shot while a car's stumble blends back: the first simulator goes.
func _state_shot_recovering() -> void:
	var b := spot()
	var p := ped(b)
	await ticks(20)
	p.state = PedImpacts.KNOCKED
	RagdollPool.of(self).knock(p, PedImpacts.STAGGER_DICT, PedImpacts.stagger_clip_for(p, Vector3(0, 0, 1)), Vector3.ZERO, Vector3(0, 0, 1.0),
		b + Vector3(0, 0.6, 0), 0.7, -1.0, impacts._on_knock_done.bind(b + Vector3(0, 0, -3), null))
	check(await until_mode(p, PedRagdoll.Mode.GETUP), "shot_recovering: the stumble ends in its blend")
	await ticks(3)
	check(rag(p) != null and rag(p).sim != null, "shot_recovering: the simulator still runs in it")
	var old := rag(p).sim
	var res := shoot(p, 1.0, "", Vector3(0, 0, 1), "WEAPON_PISTOL", rag(p).body_point("SKEL_Spine3"))
	check(str(res.get("kind", "")) == "ped", "shot_recovering: hit (%s)" % res.get("kind", ""))
	await ticks(4)
	check(sims(p) <= 1 and (not is_instance_valid(old) or old.is_queued_for_deletion() or not old.is_inside_tree() or rag(p) != null and rag(p).sim == old),
		"shot_recovering: one simulator, the first gone or in use (%d)" % sims(p))
	await until_free(p)
	await ticks(10)
	check(sims(p) == 0 and calm_skeleton(p), "shot_recovering: none after it (%d, mode %d)" % [sims(p), p.skeleton.modifier_callback_mode_process])

## [lifetime-5] a stumble that ends by itself leaves the skeleton as it was: updated on a change only.
func _state_skeleton_rests() -> void:
	var b := spot()
	var p := ped(b)
	await ticks(20)
	check(calm_skeleton(p), "skeleton_rests: on a change only before")
	p.state = PedImpacts.KNOCKED
	RagdollPool.of(self).knock(p, PedImpacts.STAGGER_DICT, PedImpacts.stagger_clip_for(p, Vector3(0, 0, 1)), Vector3.ZERO, Vector3(0, 0, 1.0),
		b + Vector3(0, 0.6, 0), 0.7, -1.0, impacts._on_knock_done.bind(b + Vector3(0, 0, -3), null))
	await until_free(p)
	await ticks(10)
	check(sims(p) == 0 and calm_skeleton(p), "skeleton_rests: and after a stumble (mode %d)" % p.skeleton.modifier_callback_mode_process)

## [state-8, numeric-4] the part a bullet strikes is the body's, not the standing pose's.
func _state_part_lying() -> void:
	var b := spot()
	var p := ped(b)
	p.set_meta("qc_health", 100000.0)
	await ticks(20)
	shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_PUMPSHOTGUN")   # (that always fells)
	var w := watch(p)
	var down := false
	for i in 200:
		await ticks(1)
		var r := rag(p)
		if r != null and r.sim != null and r.is_live() and hips(w) < 0.3:
			down = true
			break
	check(down, "part_lying: it lies, its ragdoll live")
	# (until its head is all but still: in motion the drawn head is a step, up to 6 cm, behind its body)
	for i in 60:
		var was: Vector3 = w.cur[4]
		await ticks(1)
		if i >= 8 and w.cur[4].distance_to(was) < 0.008:
			break
	check(rag(p) != null and rag(p).sim != null, "part_lying: ... and still a ragdoll")
	if rag(p) == null or rag(p).sim == null:
		return
	for q in [["SKEL_Head", 4, ["HEAD", "NECK"]], ["SKEL_L_Foot", 13, ["FOOT_LEFT", "SHIN_LEFT", "FOOT_RIGHT", "SHIN_RIGHT"]], ["SKEL_Spine3", 2, ["SPINE3", "SPINE2", "NECK", "CLAVICLE_LEFT", "CLAVICLE_RIGHT", "UPPER_ARM_LEFT", "UPPER_ARM_RIGHT", "SPINE1"]]]:
		var at: Vector3 = w.cur[q[1]]
		var got := PedCombat.body_part(p, at + Vector3.UP * 0.1, Vector3.DOWN)
		check(got in q[2], "part_lying: a bullet into its %s is that (%s)" % [q[0], got])
	p.set_meta("qc_health", 200.0)
	var crown := rag(p).body_point("SKEL_Head")   # (the skull's middle, where its body is now)
	var res := shoot(p, 25.0, "", Vector3(0.05, -1, 0.05), "WEAPON_PISTOL", crown)
	check(bool(res.get("headshot", false)), "part_lying: the head shot counts as one (%s)" % res.get("part", ""))

# --- who decides about it -----------------------------------------------------------------------------------------

## [state-2] a fleeing one who is hit and stays up or gets up runs on, with the run's clip.
func _state_flees_on() -> void:
	for how in [["WEAPON_PISTOL", 1.0], ["WEAPON_CARBINERIFLE", 1.0]]:
		var b := spot()
		var p := ped(b)
		await ticks(10)
		var re := PedReactions.of(self)
		re._start(p, PedReactions.Task.FLEE, b + Vector3(0, 0, -20))
		await ticks(60)
		check(p.clip == "loco/run", "flees_on: it runs before (%s)" % p.clip)
		cam.global_position = p.global_position + Vector3(6, 1.7, 0)
		shoot(p, how[1], "SKEL_Spine3", Vector3(0, 0, 1), how[0])
		check(rag(p) != null, "flees_on: hit, a ragdoll")
		await until_free(p)
		await ticks(20)
		var a := p.global_position
		var glide := 0
		for i in 60:
			await ticks(1)
			var v := p.global_position.distance_to(a) * 72.0
			a = p.global_position
			if v > 1.0 and not ("run" in p.clip and p.player.is_playing()):
				glide += 1
		check(re.active.has(p), "flees_on %s: the flight goes on" % how[0])
		check(glide == 0, "flees_on %s: it does not glide (%d of 60 frames in '%s')" % [how[0], glide, p.clip])

## [state-6] a fleeing one shot down for good writhes; it does not pop up and run.
func _state_flees_then_writhes() -> void:
	var b := spot()
	var p := ped(b)
	await ticks(10)
	PedReactions.of(self)._start(p, PedReactions.Task.FLEE, b + Vector3(0, 0, -20))
	await ticks(40)
	cam.global_position = p.global_position + Vector3(6, 1.7, 0)
	var w := watch(p)
	await ticks(2)
	shoot(p, 78.0, "SKEL_Spine3", Vector3(0, 0, 1), SMG)
	check(pc.is_writhing(p), "flees_then_writhes: at 122 it writhes")
	var r := await follow(w, 6.0)
	check(float(r[0]) < 0.45 and float(r[1]) < 0.6, "flees_then_writhes: down, and it stays there (low %.2f, rose to %.2f, %s)" % [r[0], r[1], p.clip])
	check(not PedReactions.of(self).active.has(p), "flees_then_writhes: no flight any more")

## [the user's rule, 12-25] a pistol's round that does not kill leaves everybody on their feet, wherever it hits, from any side, standing,
## walking, running or fighting; and it is seen: a hit moves them. Badly hurt or shot again, too. What kills
## still fells, and so do the other guns.
func _state_pistol_up() -> void:
	var low := 9.0
	var worst := ""
	var up := 0
	var n := 0
	var moved: Array[float] = []
	var steps := 0
	for bone: String in ["SKEL_Spine3", "SKEL_Spine0", "SKEL_L_UpperArm", "SKEL_R_Thigh", "SKEL_L_Calf", "SKEL_Neck_1"]:
		for move: String in ["stand", "walk", "run", "fight"]:
			for from: Vector3 in [Vector3(0, 0, 1), Vector3(0, 0, -1), Vector3(1, 0, 0)]:
				var p := ped(spot(), 0.0, move)
				await ticks(12)
				var w := watch(p)
				await ticks(2)
				var x0: Vector3 = w.cur[0]
				var res := shoot(p, 26.0, bone, from)
				var r := await follow(w, 2.6, func(i: int) -> void:
					if i == 72 and move == "stand":
						moved.append(Vector2(w.cur[0].x - x0.x, w.cur[0].z - x0.z).length()))
				n += 1
				var name := "%s %s %s (%s)" % [bone, move, from, res.get("part", res.get("kind", ""))]
				if float(r[0]) < low:
					low = float(r[0])
					worst = name
				if float(r[0]) >= 0.62 and float(r[2]) >= 0.75 and not pc.is_writhing(p) and not p.has_meta("qc_prone"):
					up += 1
				else:
					print("    down: %s low %.2f end %.2f writhes %s" % [name, r[0], r[2], pc.is_writhing(p)])
				w.queue_free()
				pc.fighters.erase(p)
				pop.peds.erase(p)
				p.queue_free()
				await ticks(1)
	check(up == n, "pistol_up: one round, %d of %d stay on their feet (the lowest hips %.2f m: %s)" % [up, n, low, worst])
	moved.sort()
	check(moved.size() > 0 and moved[moved.size() / 2] >= 0.15, "pistol_up: ... and it is a stagger (a standing one moves %.2f m in the middle case)" % (moved[moved.size() / 2] if not moved.is_empty() else -1.0))
	# round after round, down to nearly nothing; then the one that kills
	for bone: String in ["SKEL_Spine3", "SKEL_R_Thigh"]:
		var p := ped(spot())
		await ticks(12)
		var w := watch(p)
		await ticks(2)
		for i in 3:
			shoot(p, 30.0, bone)
			await ticks(20)
		var r := await follow(w, 2.6)
		check(float(r[0]) >= 0.62 and float(r[2]) >= 0.75 and not pc.is_writhing(p), "pistol_up %s: three rounds, badly hurt: on its feet (low %.2f, end %.2f)" % [bone, r[0], r[2]])
		shoot(p, 200.0, bone)
		r = await follow(w, 3.0)
		check(bool(p.get_meta("qc_dead", false)) and float(r[2]) < 0.45, "pistol_up %s: the fourth kills, and it falls (end %.2f)" % [bone, r[2]])
	for k: Array in [["SKEL_Head", 200.0, "WEAPON_PISTOL", "a shot in the head"], ["SKEL_Spine3", 60.0, "WEAPON_PUMPSHOTGUN", "a shotgun's shell, alive"]]:
		var p := ped(spot())
		await ticks(12)
		var w := watch(p)
		await ticks(2)
		shoot(p, k[1], k[0], Vector3(0, 0, 1), k[2])
		var r := await follow(w, 2.0)
		check(float(r[0]) < 0.45, "pistol_up: %s still fells (%.2f m)" % [k[3], r[0]])
	# a leg shot leaves a limp
	var q := ped(spot())
	await ticks(12)
	shoot(q, 10.0, "SKEL_R_Thigh")
	await ticks(150)
	check(PedCombat.injured_move(q, false), "pistol_up: shot in the leg it limps, though hardly hurt")

## [review 12-25] a traffic driver shot and alive keeps his seat (he was stood up in the car, or fled inside it); an officer out of the
## ragdolls' range shows the hit, and nobody in a car plays a standing clip.
func _state_seated_and_far() -> void:
	var p := ped(spot())
	p.state = AmbientPed.DRIVER
	await ticks(10)
	for bone: String in ["SKEL_Spine3", "SKEL_R_Thigh", "SKEL_Spine3"]:
		for gun: String in ["WEAPON_PISTOL", SMG]:
			shoot(p, 12.0, bone, Vector3(0, 0, 1), gun)
			await ticks(20)
	check(p.state == AmbientPed.DRIVER and rag(p) == null and not PedReactions.of(self).active.has(p) and not pc.is_writhing(p),
		"seated_and_far: the driver sits on (state %d, %s)" % [p.state, p.clip])
	var b := spot()
	var pd := _dispatch()
	await ticks(3)
	pd.player.global_position = b + Vector3(0, 0, -60)
	pd.wanted.last_seen = pd.player.global_position
	var o := pd._acquire("s_m_y_cop_01")
	check(o != null, "seated_and_far: an officer")
	if o == null:
		return
	o.global_position = b
	cam.global_position = b + Vector3(0, 1.7, -60)
	var u := PoliceDispatch.Unit.new()
	u.officers = [o]
	pd.units.append(u)
	for i in 40:
		pd._officer(u, o, DT)
		await ticks(1)
	shoot(o, 20.0, "SKEL_R_Thigh")
	pd._officer(u, o, DT)
	check("non_melee_damage" in o.clip, "seated_and_far: an officer 60 m off shows the hit (%s)" % o.clip)
	o.set_meta("shot_until_ms", 0)
	for i in 150:   # (he draws first: he had come with his gun holstered)
		pd.wanted.seen = false
		pd.wanted.last_seen = o.global_position + Vector3(0, 0, -60)   # (he has to run there)
		pd._officer(u, o, DT)
		await ticks(1)
	check("move_injured" in o.clip, "seated_and_far: and limps after it (%s; %s, %.0f m from where he should be, health %s)" % [o.clip, o.get_meta("pstate", ""), o.global_position.distance_to(pd.wanted.last_seen), o.get_meta("qc_health", 200)])

## [state-5] its upright capsule does not come back into its falling body (the player near, the real population step).
func _state_no_capsule() -> void:
	var b := spot()
	var pl := FakePlayer.new()
	add_child(pl)
	pl.global_position = b + Vector3(0, 0, -4)
	pop.player_node = pl
	pop.player_on_foot = true
	pop.max_wander = 0
	pop.max_scenario = 0
	pop.ambient = false
	world.real_pop = true
	var p := ped(b)
	p.state = AmbientPed.SCENARIO   # (no walk network here to walk on)
	await ticks(30)
	check(p.body != null, "no_capsule: a bystander near the player has it")
	for i in 3:
		shoot(p, 26.0, "SKEL_Spine3", Vector3(0, 0, 1), SMG)
		await ticks(8)
	check(pc.is_writhing(p), "no_capsule: three rounds, it writhes")
	var with := 0
	var live := 0
	for i in 200:
		await ticks(1)
		var r := rag(p)
		if r != null and r.sim != null:
			live += 1
			if p.body != null:
				with += 1
	check(live > 20 and with == 0, "no_capsule: none while its ragdoll runs (%d of %d frames)" % [with, live])
	world.real_pop = false
	pop.player_node = null
	pl.queue_free()

func _dispatch() -> PoliceDispatch:
	var scene := get_tree().current_scene
	if scene == null:
		scene = Node3D.new()
		get_tree().root.add_child(scene)
		get_tree().current_scene = scene
	var pd := PoliceDispatch.new()
	pd.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(pd)
	var pl := FakePlayer.new()
	add_child(pl)
	pd.player = pl
	var wt := Wanted.new()
	wt.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(wt)
	wt.level = 2
	wt.seen = true
	pd.wanted = wt
	return pd

## [state-4] an officer hurt badly does not fire as he falls, nor from the floor, nor spring up.
func _state_officer_down() -> void:
	var b := spot()
	var pd := _dispatch()
	await ticks(3)
	pd.player.global_position = b + Vector3(0, 0, -9)
	pd.wanted.last_seen = pd.player.global_position
	var o := pd._acquire("s_m_y_cop_01")
	check(o != null, "officer_down: an officer")
	if o == null:
		return
	o.global_position = b
	var u := PoliceDispatch.Unit.new()
	u.officers = [o]
	pd.units.append(u)
	for i in 150:
		pd._officer(u, o, DT)
		await ticks(1)
	check(int(pd.stats["shots"]) > 0, "officer_down: he fires at two stars (%d)" % int(pd.stats["shots"]))
	var w := watch(o)
	await ticks(2)
	shoot(o, 66.0, "SKEL_Spine3", Vector3(0, 0, 1), SMG)
	check(pc.is_writhing(o), "officer_down: at 134 he writhes")
	var n0 := int(pd.stats["shots"])
	var r := await follow(w, 6.0, func(_i: int) -> void:
		if u.officers.has(o):
			pd._officer(u, o, DT))
	check(int(pd.stats["shots"]) == n0, "officer_down: not a shot from the floor (%d)" % (int(pd.stats["shots"]) - n0))
	check(float(r[0]) < 0.45 and float(r[1]) < 0.6, "officer_down: down, and he stays there (low %.2f, rose to %.2f)" % [r[0], r[1]])
	# (lightly hurt he fights on)
	var o2 := pd._acquire("s_m_y_cop_01")
	o2.global_position = b + Vector3(3, 0, 0)
	u.officers.append(o2)
	for i in 40:
		pd._officer(u, o2, DT)
		await ticks(1)
	shoot(o2, 5.0)
	n0 = int(pd.stats["shots"])
	var fell := [0]
	for i in 72 * 6:
		await ticks(1)
		if u.officers.has(o2):
			if rag(o2) != null and int(pd.stats["shots"]) > n0:
				fell[0] += 1
			pd._officer(u, o2, DT)
	check(fell[0] == 0, "officer_down: none while the ragdoll has him")
	check(int(pd.stats["shots"]) > n0, "officer_down: lightly hurt he fights on (%d shots)" % (int(pd.stats["shots"]) - n0))
	o.queue_free()
	o2.queue_free()
	pd.player.queue_free()
	pd.wanted.queue_free()
	pd.queue_free()

## [state-9] a fighter hit, his friend killed meanwhile: he loses heart, but flees once he is up, and runs.
func _state_buddy_killed() -> void:
	var b := spot()
	PED = "a_m_m_hillbilly_01"
	var p := ped(b, 0.0, "fight")
	PED = "a_m_y_hipster_01"
	await ticks(30)
	shoot(p, 1.0)
	check(rag(p) != null and p.state == PedImpacts.KNOCKED, "buddy_killed: hit, the ragdoll has him")
	await ticks(10)
	for i in 40:
		pc.buddy_killed(p, b + Vector3(0, 0, -10))
		if not pc.is_fighting(p):
			break
	check(not pc.is_fighting(p), "buddy_killed: he loses heart")
	var wrong := 0
	var glide := 0
	var ran := 0
	var a := p.global_position
	for i in 72 * 5:
		await ticks(1)
		var r := rag(p)
		if r != null and p.state != PedImpacts.KNOCKED:
			wrong += 1
		var v := p.global_position.distance_to(a) * 72.0
		a = p.global_position
		if r == null and v > 1.0:
			if "run" in p.clip and p.player.is_playing():
				ran += 1
			else:
				glide += 1
	check(wrong == 0, "buddy_killed: nobody else decides about him while the ragdoll has him (%d frames)" % wrong)
	check(ran > 30 and glide == 0, "buddy_killed: then he runs (%d frames), he does not glide (%d in '%s')" % [ran, glide, p.clip])

## A blow while the ragdoll has it: the ragdoll keeps it.
func _state_struck() -> void:
	var b := spot()
	var p := ped(b)
	await ticks(20)
	shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_CARBINERIFLE")
	await ticks(15)
	PedReactions.of(self).stagger(p, "melee@unarmed@streamed_core", "non_melee_damage_front", b + Vector3(0, 0, -2))
	var wrong := 0
	for i in 200:
		if rag(p) == null:
			break
		if p.state != PedImpacts.KNOCKED:
			wrong += 1
		await ticks(1)
	check(wrong == 0, "struck: the ragdoll keeps it (%d frames in state %d)" % [wrong, p.state])

## [state-10] who was to stay up and is killed by something else than a bullet falls.
func _state_killed_standing() -> void:
	for i in 8:
		var how := "fire" if i % 2 == 0 else "blow"
		var b := spot()
		var p := ped(b, 0.0, "fight")
		await ticks(40)
		var w := watch(p)
		await ticks(2)
		shoot(p, 1.0)
		var br := rag(p).brain
		check(br != null and br.stay_until > 0.0, "killed_standing: hit, it is to stay up")
		# (killed just before it would have been steady again)
		while br.t < br.stay_until - 0.12:
			await ticks(1)
		p.set_meta("qc_health", 0.0)
		CombatDeath.kill(p, Vector3.UP if how == "fire" else Vector3(0, 0, 1), "", "", false)
		var r := await follow(w, 4.0)
		check(float(r[2]) < 0.45, "killed_standing %s: it lies (%.2f m)" % [how, r[2]])
		check(is_instance_valid(p) and (rag(p) != null or p.has_node("DeathDriver")), "killed_standing %s: a body a bullet can still hit" % how)

# --- places -------------------------------------------------------------------------------------------------------

## [state-3, numeric-1] over an edge 8 m up: it falls to the ground, dead or alive.
func _state_over_the_edge() -> void:
	for dead in [true, false]:
		var b := spot()
		var roof := _floor(b + Vector3(0, 8, -4.3), Vector3(8, 0.5, 10))
		await ticks(2)
		var p := ped(b + Vector3(0, 8, 0))
		cam.global_position = b + Vector3(7, 6, 0)
		await ticks(20)
		p.set_meta("qc_health", 101.0 if dead else 100000.0)
		var w := watch(p)
		await ticks(2)
		shoot(p, 30.0 if dead else 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_PUMPSHOTGUN" if not dead else "WEAPON_CARBINERIFLE")
		var hung := [0]
		var last := [w.cur[0]]
		await follow(w, 7.0, func(_i: int) -> void:
			var h := hips(w)
			if h > 1.3 and h < 7.6 and w.cur[0].distance_to(last[0]) * 72.0 < 1.0:
				hung[0] += 1
			last[0] = w.cur[0])
		var who := "dead" if dead else "alive"
		check(hung[0] < 4, "over_the_edge %s: it does not hang in the air (%d frames)" % [who, hung[0]])
		check(hips(w) < 1.3, "over_the_edge %s: at the bottom in the end (hips %.2f m)" % [who, hips(w)])
		check(p.global_position.y < 0.3, "over_the_edge %s: its node too (%.2f m)" % [who, p.global_position.y])
		roof.queue_free()

## [numeric-6] a metre down off a ledge: it gets up on the ground there, not above it.
func _state_getup_place() -> void:
	var b := spot()
	var ledge := _floor(b + Vector3(0, 1, -4.4), Vector3(8, 0.3, 10))
	await ticks(2)
	var p := ped(b + Vector3(0, 1, 0))
	p.set_meta("qc_health", 100000.0)
	await ticks(20)
	shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_PUMPSHOTGUN")
	var w := watch(p)
	check(await until_mode(p, PedRagdoll.Mode.GETUP), "getup_place: it gets up")
	var h0 := w.cur[0]
	await ticks(33)
	check(h0.z - b.z > 0.8, "getup_place: over the ledge (%.2f m)" % (h0.z - b.z))
	check(absf(p.global_position.y) < 0.06, "getup_place: its node on the ground (%.2f m)" % p.global_position.y)
	ledge.queue_free()

## [numeric-3] up from its front: it is where it is drawn when its own clip takes over.
func _state_up_from_front() -> void:
	var n := 0
	for i in 8:
		var b := spot()
		var p := ped(b)
		await ticks(20)
		shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, -1), "WEAPON_CARBINERIFLE")
		var w := watch(p)
		if not await until_mode(p, PedRagdoll.Mode.GETUP) or rag(p) == null or rag(p)._getup_clip != "front":
			continue
		n += 1
		await until_free(p)
		var off := w.cur[0] - p.global_position
		off.y = 0.0
		check(off.length() < 0.2, "up_from_front: the drawn hips over the ped's own place (%.2f m off)" % off.length())
		if n >= 3:
			break
	check(n > 0, "up_from_front: some fell on their front (%d)" % n)

# --- the pool -----------------------------------------------------------------------------------------------------

## [numeric-5] four fall; a bullet into an old corpse does not stop one of them in the air. Nor does a blast's fifth.
func _state_pool_full() -> void:
	for how in ["corpse", "blast"]:
		var b := spot()
		var old := ped(b + Vector3(-1.5, 0, 0))
		await ticks(20)
		old.set_meta("qc_health", 101.0)
		if how == "corpse":
			shoot(old, 50.0)
			await ticks(150)
		var four: Array = []
		for i in 4:
			four.append(ped(b + Vector3(i * 1.3, 0, 0)))
		cam.global_position = b + Vector3(2, 1.7, -7)
		await ticks(20)
		var ws: Array = []
		for p in four:
			ws.append(watch(p))
			shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_CARBINERIFLE")
			await ticks(1)
		await ticks(12)
		var rs: Array = four.map(func(p) -> PedRagdoll: return rag(p))
		if how == "corpse":
			shoot(old, 1.0, "SKEL_Spine3", Vector3(0.1, -1, 0.1))
		else:
			old.set_meta("qc_health", 0.0)
			CombatDeath.kill(old, Vector3(1, 0, 0), "", "", true)
		await ticks(3)
		var kept := 0
		for i in 4:
			if rs[i] != null and is_instance_valid(rs[i]) and rs[i].is_live():
				kept += 1
		check(kept == 4, "pool_full %s: the four go on falling (%d)" % [how, kept])
		await ticks(200)

## [merge-1] one shell into a group with the places nearly full: who waits for his ragdoll and dies of the next pellet keeps
## his place in the queue (it was counted against him: the dying clip on the spot).
func _state_queued_full() -> void:
	var b := spot()
	var four: Array = []
	for i in 4:
		four.append(ped(b + Vector3(i * 1.3, 0, 0)))
	cam.global_position = b + Vector3(2, 1.7, -7)
	await ticks(20)
	for i in 2:
		shoot(four[i], 1.0)
		await ticks(1)
	await ticks(6)
	shoot(four[2], 1.0)
	shoot(four[3], 1.0)
	check(RagdollPool.waits(four[3]), "queued_full: the fourth waits")
	shoot(four[3], 500.0)
	check(bool(four[3].get_meta("qc_dead", false)), "queued_full: the next pellet kills him")
	await ticks(4)
	check(rag(four[3]) != null, "queued_full: and his body falls")
	var r := await follow(watch(four[3]), 4.0)
	check(float(r[2]) < 0.45, "queued_full: he lies (%.2f m)" % r[2])

## [merge-2] the car that knocked him down is gone (a police car, the stars over) before he is up: he is handed back.
func _state_car_gone() -> void:
	for gone in [false, true]:
		var b := spot()
		var p := ped(b)
		await ticks(20)
		var car := GtaVehicle.new()
		car.freeze = true
		add_child(car)
		car.global_position = b + Vector3(0, 0.5, 2)
		impacts._knock(p, car, Vector3(0, 0, -7), Vector3(0, 0, -5), b + Vector3(0, 0.6, 0.2), 1.0, 7.0, Vector3(0, 0, -1), false)
		var what := "car_gone %s" % ("freed" if gone else "there")
		check(rag(p) != null and RagdollPool.holds(p), what + ": he is knocked down")
		await ticks(30)
		if gone:
			car.free()
		check(await until_free(p, 15.0), what + ": his ragdoll ends")
		await ticks(3)
		check(is_instance_valid(p) and not RagdollPool.holds(p) and not p.has_meta("qc_held"), what + ": and he is handed back")
		if is_instance_valid(car):
			car.free()

## [release-1] thrown over a fence or a rail and left hanging there, higher than counts as down: it gets up in the end (a living
## one had no limit: it hung until the player left, and kept one of the four places).
func _state_hung() -> void:
	var b := spot()
	var p := ped(b)
	p.set_meta("qc_health", 100000.0)
	await ticks(20)
	shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_PUMPSHOTGUN")
	await ticks(12)
	var r := rag(p)
	check(r != null and r.brain != null and r.brain.thrown, "hung: it is thrown")
	if r == null:
		return
	var rid: RID = r.bodies[r.root_body].get_rid()
	var at: Transform3D = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM)
	at.origin.y = b.y + 1.35
	var up := -1
	for i in 72 * 9:
		if not is_instance_valid(r) or r.mode == PedRagdoll.Mode.GETUP:
			up = i
			break
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM, at)
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, Vector3.ZERO)
		await ticks(1)
	check(up > 72 and up < 72 * 6, "hung: it gets up (after %.1f s)" % (up / 72.0))
	check(await until_free(p), "hung: and is handed back")
	await ticks(5)
	check(is_instance_valid(p) and absf(p.global_position.y - b.y) < 0.06, "hung: on the ground (%.2f m)" % (p.global_position.y - b.y))

## [release-2] the numbers are the player's own game's when its file is there; ours fill what is missing.
func _state_tuning() -> void:
	const T := preload("res://scripts/physics/shot_tuning.gd")
	var own: Dictionary = T.named_set("normal")
	check(own.size() == T.OWN_SET.size(), "tuning: a whole set (%d values)" % own.size())
	if not T._have:
		print("skip  tuning (no shot_tuning.json)")
		return
	for k: String in T.SETS:
		check((T.SETS[k] as Dictionary).has_all(T.OWN_SET.keys()), "tuning: %s is whole" % k)
		for o: String in T.OVER.get(k, {}):
			check(is_equal_approx(float(T.SETS[k][o]), float(T.OVER[k][o])), "tuning: %s %s is ours" % [k, o])
	check(T.RAPID_COUNT > 0 and T.KILL_MULT > 1.0 and T.MIN_DOWN_S > 0.5 and T.MIN_DOWN_S < 10.0, "tuning: the rules' units")

## [state-12] a car over someone the ragdoll has kills him, as it would have before he was shot.
func _state_run_over() -> void:
	var model := ""
	for m in ["tailgater", "asea", "buffalo2"]:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
			model = m
			break
	if model == "":
		print("skip  run_over (no car exported)")
		return
	for how in ["lying", "getting up"]:
		var b := spot()
		var p := ped(b)
		await ticks(20)
		shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_CARBINERIFLE")
		var car := GtaVehicle.new()
		add_child(car)
		car.spawn(model)
		car.wait_for_ground = false
		car.freeze = true
		car.global_position = b + Vector3(12, 0.6, 1)
		if how == "getting up":
			await until_mode(p, PedRagdoll.Mode.GETUP)
			await ticks(30)
		else:
			await ticks(60)
		var k0 := int(impacts.stats["kills"])
		# (the car's box over him at 20 m/s: the impact step's own test)
		car.global_position = p.global_position + Vector3(0, 0.6, 1.0)
		for i in 3:
			impacts._pp_tick = -1
			impacts._check_car(car, Vector3(0, 0, -20), DT, Time.get_ticks_msec())
			await ticks(1)
		check(int(impacts.stats["kills"]) > k0 and bool(p.get_meta("qc_dead", false)), "run_over %s: he dies" % how)
		car.queue_free()
		var w := watch(p)
		var r := await follow(w, 5.0)
		check(float(r[2]) < 0.6, "run_over %s: and lies (%.2f m)" % [how, r[2]])

## [numeric-7] a minigun held on a body: it is pushed along, it does not take off.
func _state_minigun() -> void:
	var b := spot()
	var p := ped(b)
	await ticks(20)
	p.set_meta("qc_health", 101.0)
	shoot(p, 50.0, "SKEL_Head", Vector3(0, 0, 1))
	await ticks(50)
	var info: Dictionary = WeaponData.get_info("WEAPON_MINIGUN").duplicate()
	var fast := 0.0
	var hit := 0
	for i in 72 * 2:
		await ticks(1)
		var r := rag(p)
		if r == null or r.sim == null:
			if i % 2 == 0:
				shoot(p, 1.0, "SKEL_Spine3", Vector3(0, -0.25, 1), "WEAPON_MINIGUN")
			continue
		var at := r.root_centre()
		if i % 2 == 0:
			var d := Vector3(0, -0.12, 1).normalized()
			if bool(CombatHits.shoot(shooter, at - d * 4.0, d, info).get("moved", false)):
				hit += 1
		if rag(p) != null and rag(p).sim != null and not rag(p).bodies.is_empty():
			fast = maxf(fast, rag(p).bodies[rag(p).root_body].linear_velocity.length())
	print("     minigun: %d rounds into it, the hips at %.1f m/s at most" % [hit, fast])
	check(hit > 40, "minigun: the rounds hit (%d)" % hit)
	check(fast < 5.0, "minigun: the body does not take off (%.1f m/s)" % fast)

## [numeric-8] the death clips' ways are asked for at the start, with the clips.
func _state_ways_warm() -> void:
	var was: bool = FrameProbe.installed
	FrameProbe.installed = true
	PlayerWeapons.startup_warm([])
	var missing := []
	for c in ["ko_shot_torso_f", "ko_shot_torso_b", "ko_shot_torso_l", "ko_shot_torso_r", "ko_shotbig_torso_f", "ko_shotbig_torso_b", "ko_shotbig_torso_l", "ko_shotbig_torso_r"]:
		var info := ClipDicts.clip_info("dam_ko@shot", c)
		if info.is_empty():
			continue
		var path := ClipDicts.file_path(info["file"])
		if not ClipDicts._anims.has("dam_ko@shot/" + c) and not ClipFeed.state(path) in [ClipFeed.QUEUED, ClipFeed.LOADING, ClipFeed.DONE]:
			missing.append(c)
	FrameProbe.installed = was
	check(missing.is_empty(), "ways_warm: asked for (%s not)" % [missing])

# --- the long run -------------------------------------------------------------------------------------------------

func _counts() -> Dictionary:
	var every := 0
	var skels := 0
	var bodies := 0
	for n in get_tree().root.find_children("*", "Skeleton3D", true, false):
		skels += 1
		if (n as Skeleton3D).modifier_callback_mode_process != Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL:
			every += 1
	for n in get_tree().root.find_children("*", "PhysicalBone3D", true, false):
		bodies += 1
	var pool := RagdollPool.of(self)
	pool._live_prune()
	var re := PedReactions.of(self)
	var cash := 0   # (the piles beside the dead: they have their own time)
	for c in get_tree().root.find_children("Pickups", "", true, false):
		cash += _tree_size(c)
	return {"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)) - cash, "orphans": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
		"skeletons": skels, "every_frame": every, "ragdoll_bodies": bodies, "live": pool.live.size(), "queue": pool._queue.size(), "shot_queue": pool._shot_queue.size(),
		"corpses": pool.corpse_list().size(), "corpse_refs": pool.corpses.size(), "fighters": pc.fighters.size(), "active": re.active.size(), "peds": pop.peds.size()}

## The living go back to the population's pool and come out of it again, as in the game: what a reaction leaves on one stays.
var stock: Array = []

func _out(at: Vector3, move: String) -> AmbientPed:
	while not stock.is_empty():
		var any = stock.pop_back()
		if not is_instance_valid(any) or (any as Node).is_queued_for_deletion():
			continue
		var p: AmbientPed = any
		pop._pool.clear()
		p.visible = true
		p.process_mode = Node.PROCESS_MODE_INHERIT
		p.clip = ""
		p.global_position = at
		p.rotation.y = 0.0
		p.state = AmbientPed.WAIT
		pop.peds.append(p)
		p.play("loco", "", "idle" if move in ["stand", "fight"] else move, 0.0)
		if move == "fight":
			pc.fighters[p] = {"mode": PedCombat.Mode.GUN, "weapon": "WEAPON_PISTOL", "t": 0.0, "gap": 99.0, "gun": null}
		return p
	return ped(at, 0.0, move)

## What the tree is made of: "parent/class script" -> how many.
func _kinds() -> Dictionary:
	var d := {}
	for n in get_tree().root.find_children("*", "", true, false):
		var k := "%s < %s %s" % [n.get_parent().name.left(24).rstrip("0123456789@"), n.get_class(), n.get_script().resource_path.get_file() if n.get_script() else ""]
		d[k] = int(d.get(k, 0)) + 1
	return d

func _tree_size(n: Node) -> int:
	var c := 1
	for k in n.get_children(true):
		c += _tree_size(k)
	return c

## About 200 people shot in every way; then nothing is left that was not there before.
func _state_endurance() -> void:
	var fresh := ped(spot())
	await ticks(5)
	var size0 := _tree_size(fresh)
	stock.append(fresh)
	pop.peds.erase(fresh)
	pop._release(fresh)
	var n := int(OS.get_environment("QC_SR_PEOPLE")) if OS.get_environment("QC_SR_PEOPLE") != "" else 200
	var rounds := n / 8
	var before := {}
	var kinds0 := {}
	var hurt := 0
	var ways := {}
	for i in rounds + 2:
		if i == 2:   # (two rounds first: the spares, the effects' and sounds' own pools)
			stock.clear()
			await _calm_down()
			before = _counts()
			kinds0 = _kinds()
		var b := spot()
		b.z = 600.0 + (i % 5) * 20.0
		cam.global_position = b + Vector3(4, 1.7, -7)
		var ps: Array = []
		for k in 8:
			ps.append(_out(b + Vector3((k % 4) * 1.3, 0, (k / 4) * 2.0), ["stand", "walk", "run", "fight"][(i + k) % 4]))
		await ticks(12)
		for k in 8:
			var p: AmbientPed = ps[k]
			var way := (i * 3 + k) % 10
			ways[way] = int(ways.get(way, 0)) + 1
			hurt += 1
			match way:
				0: shoot(p, 150.0)                       # dead, the clip
				1: shoot(p, 150.0, "SKEL_Head")          # dead, the ragdoll
				2: shoot(p, 1.0)
				3: shoot(p, 1.0, "SKEL_Spine3", Vector3(0, 0, 1), "WEAPON_CARBINERIFLE")
				4: shoot(p, 70.0, "SKEL_Spine3", Vector3(0, 0, 1), SMG)   # writhes
				5:
					for z in 4:
						shoot(p, 29.0)                   # queued with the one before, dies
				6:
					p.state = PedImpacts.KNOCKED
					if RagdollPool.of(self).knock(p, PedImpacts.STAGGER_DICT, PedImpacts.stagger_clip_for(p, Vector3(1, 0, 0)), Vector3.ZERO, Vector3(2, 0, 0),
							p.global_position + Vector3(0, 0.6, 0), 0.7, -1.0 if i % 2 == 0 else 0.2, impacts._on_knock_done.bind(b, null)) == null:
						p.state = AmbientPed.WANDER
				7:
					p.set_meta("qc_health", 0.0)
					CombatDeath.kill(p, Vector3(0, 0, 1), "", "", true)
				8: shoot(p, 1.0, "SKEL_R_Thigh")
				9:
					shoot(p, 1.0)
					pop.peds.erase(p)
					pop._release(p)                      # taken away in mid-reaction
					stock.push_front(p)
			if k % 3 == 2:
				await ticks(4)
		await ticks(50)
		for k in 8:                                      # again: falling, lying, getting up, dead
			if is_instance_valid(ps[k]) and (i + k) % 3 == 0 and (ps[k] as Node3D).visible:
				shoot(ps[k], [1.0, 40.0, 150.0][(i + k) % 3])
		await ticks(60)
		if i % 4 == 3:
			(ps[2] as Node).queue_free()                 # (freed under the ragdoll)
		await ticks(40 + (i % 3) * 60)
		for p in ps:
			if not is_instance_valid(p) or stock.has(p):
				continue
			if p.get_meta("qc_dead", false):
				pop.peds.erase(p)
				(p as Node).queue_free()
			elif pop.peds.has(p):
				pop.peds.erase(p)
				pop._release(p)                          # (whatever it is doing: falling, getting up, fleeing)
				stock.push_front(p)
		await ticks(3)
	for p in stock.duplicate():
		if not is_instance_valid(p) or p.is_queued_for_deletion():
			stock.erase(p)
	await ticks(72 * 3)
	var bad := {"simulators": 0, "every_frame": 0, "held": 0, "ragdoll": 0, "bigger": 0, "writhing": 0, "lifted": 0}
	for p: AmbientPed in stock:
		bad["simulators"] += p.skeleton.find_children("*", "PhysicalBoneSimulator3D", false, false).filter(func(n: Node) -> bool: return n.get_child_count() > 0).size()
		bad["every_frame"] += 0 if calm_skeleton(p) else 1
		bad["held"] += 1 if p.state == PedImpacts.KNOCKED else 0
		bad["ragdoll"] += 1 if p.has_node("PedRagdoll") else 0
		bad["bigger"] += 1 if _tree_size(p) > size0 + 2 else 0
		bad["writhing"] += 1 if pc.fighters.has(p) or p.has_meta("qc_prone") else 0
		bad["lifted"] += 1 if p.get_child_count() > 0 and (p.skeleton.get_parent() as Node3D).top_level else 0
	print("     endurance: the %d living in the pool: %s" % [stock.size(), bad])
	for k in bad:
		check(int(bad[k]) == 0, "endurance: no one in the pool has something left of it (%s: %d of %d)" % [k, bad[k], stock.size()])
	stock.clear()
	await _calm_down()
	var after := _counts()
	print("     endurance: %d people, ways %s" % [hurt, ways])
	print("     before %s" % [before])
	print("     after  %s" % [after])
	var kinds := _kinds()
	var more := []
	for k in kinds:
		if int(kinds[k]) > int(kinds0.get(k, 0)) and not "ickup" in k and not "cash" in k:
			more.append("%s: %d -> %d" % [k, kinds0.get(k, 0), kinds[k]])
	print("     endurance: more of: %s" % [more])
	for k in ["skeletons", "every_frame", "ragdoll_bodies", "live", "queue", "shot_queue", "corpses", "fighters", "active", "orphans"]:
		var room := 42 if k == "orphans" else 0
		check(int(after[k]) <= int(before[k]) + room, "endurance: %s do not grow (%d -> %d)" % [k, before[k], after[k]])
	check(int(after["nodes"]) <= int(before["nodes"]) + 10, "endurance: nodes do not grow (%d -> %d)" % [before["nodes"], after["nodes"]])

func _calm_down() -> void:
	await _clear()
	pop._pool.clear()
	for c in pop.get_children():
		if c is AmbientPed:
			c.queue_free()
	await ticks(72 * 8)
