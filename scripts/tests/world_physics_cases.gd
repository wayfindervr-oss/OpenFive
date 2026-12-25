extends Node
## The cases of test_world_physics.gd (see there). Each prints "ok" / "FAIL" lines and a measured line ("     ...").

var fails := 0
var only: PackedStringArray = PackedStringArray()
var floor_body: StaticBody3D
var cam: Camera3D
var pop: PedPopulation
var impacts: PedImpacts
const PED := "a_m_y_hipster_01"
const DT := 1.0 / 72.0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func want(c: String) -> bool:
	return only.is_empty() or only.has(c)

func run() -> int:
	if OS.has_environment("QC_TEST_ONLY"):
		only = OS.get_environment("QC_TEST_ONLY").split(",")
	floor_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	add_child(floor_body)
	cam = Camera3D.new()
	add_child(cam)
	cam.global_position = Vector3(0, 1.7, 6)
	cam.current = true
	if OS.get_environment("QC_TEST_DBG") == "1":
		add_child(load("res://scripts/tests/world_physics_dbg.gd").new())
	await get_tree().physics_frame
	var have_peds := DirAccess.dir_exists_absolute("res://gamedata/population/peds/%s/0" % PED)
	var have_rag := PedRagdoll.available()
	if want("pool") and have_peds and have_rag:
		await _case_pool()
	if want("runover"):
		if not have_peds or not have_rag or _car_model().is_empty():
			print("skip  runover (ped / ragdoll / vehicle data not exported)")
		else:
			for v in (Array(OS.get_environment("QC_TEST_V").split(",")).map(func(x): return float(x)) if OS.has_environment("QC_TEST_V") else [1.8, 5.0, 15.0, 30.0]):
				await _case_runover(v)
	if want("stagger") and have_peds and have_rag:
		await _case_stagger()
	if want("perf") and have_peds and have_rag and not _car_model().is_empty():
		await _case_perf()
	if want("dodge") and have_peds and not _car_model().is_empty():
		await _case_dodge()
	if want("props"):
		var ps: Script = load("res://scripts/tests/world_physics_props.gd")
		if ps == null or not ps.can_instantiate():
			check(false, "props: the cases compile")
		else:
			var pc: Node = ps.new()
			add_child(pc)
			fails += int(await pc.call("run", self))
	if want("median"):
		var ms: Script = load("res://scripts/tests/world_physics_median.gd")
		if ms == null or not ms.can_instantiate():
			check(false, "median: the case compiles")
		else:
			var mc: Node = ms.new()
			add_child(mc)
			fails += int(await mc.call("run", self))
	return fails

func _car_model() -> String:
	for m in ["tailgater", "asea", "buffalo2"]:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
			return m
	return ""

## The population's animation step (its update is off here): every ped but a ragdoll's (PedRagdoll steps its own).
class Animator extends Node:
	var pop: PedPopulation
	func _physics_process(d: float) -> void:
		if pop == null:
			return
		for p in pop.peds:
			if is_instance_valid(p) and p.state != 103:
				p.advance(d)

func _setup_pop() -> void:
	if pop != null and is_instance_valid(pop):
		return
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

func _ped(at: Vector3, yaw := 0.0) -> AmbientPed:
	_setup_pop()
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

func _clear_peds() -> void:
	if pop == null:
		return
	for p in pop.get_children():
		p.queue_free()
	pop.peds.clear()
	await get_tree().physics_frame

## A car driven straight down -Z at v (its speed held until it reaches the ped, then coasting).
func _case_runover(v: float) -> void:
	await _clear_peds()
	var lane := Vector3(v * 40.0, 0, 0)   # (each speed on its own stretch of the floor)
	cam.global_position = lane + Vector3(4, 1.7, 0)
	var ped := _ped(lane + Vector3(0, 0, 0), 0.0)
	if ped == null:
		check(false, "ped loads")
		return
	var car := GtaVehicle.new()
	add_child(car)
	car.spawn(_car_model())
	car.wait_for_ground = false
	var start_z := 4.0 + v * 0.6
	car.global_position = lane + Vector3(0, 0.6, start_z)
	for i in 30:
		await get_tree().physics_frame
	var holder := SpeedHolder.new()
	holder.car = car
	holder.v = v
	holder.until_z = lane.z + 0.0
	add_child(holder)
	var hits0 := int(impacts.stats["hits"])
	var car_v_before := v
	var hit_frame := -1
	var max_live := 0
	var t_total := 0.0
	var phys_us := 0
	var post_us := 0
	var pre_us := 0
	var post_sum := 0
	var post_n := 0
	var pos_hit := Vector3.ZERO
	var got_up := false
	var settled_t := -1.0
	var min_pelvis := INF
	var saw_getup := false
	var up0 := int(RagdollPool.of(self).stats["got_up"])
	for i in 72 * 12:
		await get_tree().physics_frame
		t_total += DT
		var pf := int(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1e6)
		phys_us = maxi(phys_us, pf)
		if hit_frame >= 0 and i > hit_frame + 1:
			post_us = maxi(post_us, pf)
			post_sum += pf
			post_n += 1
		elif hit_frame < 0 and i > 5:
			pre_us = maxi(pre_us, pf)
		if hit_frame < 0 and int(impacts.stats["hits"]) > hits0:
			hit_frame = i
			pos_hit = ped.global_position
			car_v_before = holder.v_at_release if holder.released else v
			holder.queue_free()
		if is_instance_valid(ped) and ped.clip.begins_with("get_up"):
			saw_getup = true
		if hit_frame >= 0 and is_instance_valid(ped) and ped.has_node("PedRagdoll"):
			var rr: PedRagdoll = ped.get_node("PedRagdoll")
			if rr.is_live():
				min_pelvis = minf(min_pelvis, rr.root_position().y - ped.global_position.y)
		if is_instance_valid(ped) and ped.has_node("PedRagdoll"):
			max_live = maxi(max_live, RagdollPool.of(self).count_live())
		if hit_frame >= 0 and i - hit_frame == 36:
			var cv := car.linear_velocity.length()
			print("     %.0f m/s: car speed %.1f m/s 0.5 s after the hit (%.1f before)" % [v, cv, car_v_before])
			check(car_v_before - cv < 3.0 + v * 0.12, "%.0f m/s: the car is not stopped by the ped (lost %.1f m/s)" % [v, car_v_before - cv])
		if hit_frame >= 0 and is_instance_valid(ped) and not ped.has_node("PedRagdoll") and ped.state in [AmbientPed.AWAY, PedReactions.REACT]:
			got_up = true
			break
		if hit_frame >= 0 and is_instance_valid(ped) and ped.has_node("PedRagdoll"):
			var r: PedRagdoll = ped.get_node("PedRagdoll")
			if r.mode == PedRagdoll.Mode.FROZEN and settled_t < 0.0:
				settled_t = float(i - hit_frame) * DT
				break
	if is_instance_valid(ped):
		print("     %.0f m/s: after %.1f s the ped's state %d, ragdoll %s, clip %s" % [v, t_total, ped.state, ped.has_node("PedRagdoll"), ped.clip])
	check(hit_frame >= 0, "%.0f m/s: the car hits the ped" % v)
	if hit_frame < 0:
		car.queue_free()
		return
	var h: Dictionary = impacts.last_hit
	print("     %.0f m/s: impact %.1f m/s, damage %.0f, killed %s, the hit's own cost %.2f ms (blood %.2f, sound %.2f, ragdoll %.2f, crime %.2f), ragdoll build %.2f ms" % [v,
		float(h.get("speed", 0.0)), float(h.get("damage", 0.0)), h.get("killed", false),
		int(impacts.stats["hit_us_last"]) / 1000.0, int(impacts.stats.get("last_blood_us", 0)) / 1000.0,
		int(impacts.stats.get("last_sound_us", 0)) / 1000.0, int(impacts.stats.get("last_ragdoll_us", 0)) / 1000.0,
		int(impacts.stats.get("last_crime_us", 0)) / 1000.0, PedRagdoll.build_us_last / 1000.0])
	if v < PedImpacts.KNOCK_FALL_V:
		print("     %.1f m/s: lowest pelvis while staggering %.2f m" % [v, min_pelvis])
		check(not bool(h.get("killed", true)), "%.1f m/s: the ped survives" % v)
		check(min_pelvis > 0.6 and not saw_getup, "%.1f m/s: a stumble, not a fall (pelvis down to %.2f m)" % [v, min_pelvis])
		check(got_up, "%.1f m/s: it keeps its balance and walks off (%.1f s)" % [v, t_total])
	elif v <= 6.0:
		print("     %.0f m/s: lowest pelvis %.2f m" % [v, min_pelvis])
		check(not bool(h.get("killed", true)), "%.0f m/s: the ped survives" % v)
		check(saw_getup, "%.0f m/s: knocked down: the get-up clip plays (get_up@standard)" % v)
		check(got_up and int(RagdollPool.of(self).stats["got_up"]) > up0, "%.0f m/s: knocked down, the ped gets up and walks off (%.1f s)" % [v, t_total])
	else:
		check(bool(h.get("killed", false)), "%.0f m/s: the ped is killed" % v)
		check(settled_t > 0.0 and settled_t < PedRagdoll.MAX_SIM_S + 0.5, "%.0f m/s: the body settles and freezes (%.1f s)" % [v, settled_t])
		if is_instance_valid(ped):
			var root_b := ped.skeleton.global_transform * ped.skeleton.get_bone_global_pose(ped.skeleton.find_bone("SKEL_Pelvis"))
			var thrown := Vector2(root_b.origin.x - pos_hit.x, root_b.origin.z - pos_hit.z).length()
			print("     %.0f m/s: thrown %.1f m, body at height %.2f m" % [v, thrown, root_b.origin.y])
			check(root_b.origin.y < 0.6 and root_b.origin.y > -0.2, "%.0f m/s: the body lies on the floor (pelvis %.2f m)" % [v, root_b.origin.y])
			check(thrown > v * 0.25, "%.0f m/s: thrown along (%.1f m)" % [v, thrown])
			check(ped.get_node("PedRagdoll").get_child_count() == 0 and ped.skeleton.get_node_or_null("Ragdoll") == null,
				"%.0f m/s: no bodies left after the freeze" % v)
	car.queue_free()
	await get_tree().physics_frame

## Six deaths at once: never more than MAX_LIVE simulating; the build's cost.
func _case_pool() -> void:
	await _clear_peds()
	cam.global_position = Vector3(-200, 1.7, 6)
	var peds: Array = []
	for i in 6:
		var p := _ped(Vector3(-200 + i * 1.5, 0, 0))
		if p == null:
			check(false, "ped loads")
			return
		peds.append(p)
	# (Jolt round 2) the pool from the start, as PedImpacts makes it in the game: its spare body sets are made ahead
	var pool := RagdollPool.of(self)
	for _i in 8:
		await get_tree().physics_frame
	var build_max := 0
	RagdollPool.start_costs.clear()
	var t0 := Time.get_ticks_usec()
	for p in peds:
		var tb := Time.get_ticks_usec()
		pool.kill(p, Vector3.ZERO, Vector3(0, 1, -6), (p as Node3D).global_position + Vector3.UP, 1.0)
		build_max = maxi(build_max, Time.get_ticks_usec() - tb)
	var kill_us := Time.get_ticks_usec() - t0
	var max_live := 0
	var step_max := 0.0
	var all_frozen_at := -1.0
	for i in 72 * 8:
		await get_tree().physics_frame
		max_live = maxi(max_live, pool.count_live())
		step_max = maxf(step_max, Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS))
		if pool.count_live() == 0 and all_frozen_at < 0.0:
			all_frozen_at = i * DT
			break
	var costs: Array = RagdollPool.start_costs.slice(-6)
	for c in costs:
		build_max = maxi(build_max, int(c[0]))
	print("     pool: each death's ragdoll (total / build / start / [make, joints, add, place] us): %s, spare sets used %d" % [costs, PedRagdoll.spares_used])
	print("     pool: 6 kills in %.2f ms (one ragdoll built in %.2f ms at most, PedRagdoll.build %.2f ms), max live %d, all settled at %.1f s" % [
		kill_us / 1000.0, build_max / 1000.0, PedRagdoll.build_us_last / 1000.0, max_live, all_frozen_at])
	check(max_live <= RagdollPool.MAX_LIVE, "pool: at most %d live (%d)" % [RagdollPool.MAX_LIVE, max_live])
	check(int(pool.stats["frozen_early"]) >= 2, "pool: the oldest froze to make room (%d)" % int(pool.stats["frozen_early"]))
	check(all_frozen_at > 0.0 and all_frozen_at < 7.0, "pool: every ragdoll settles and sleeps (%.1f s)" % all_frozen_at)
	check(build_max < 5000, "pool: a ragdoll's build under 5 ms (%.2f ms)" % (build_max / 1000.0))

## A shot that does not kill: an active stagger that keeps its balance, then the ped reacts.
func _case_stagger() -> void:
	await _clear_peds()
	var at0 := Vector3(300, 0, -300)
	cam.global_position = at0 + Vector3(3, 1.7, 3)
	var ped := _ped(at0)
	if ped == null:
		return
	ped.state = AmbientPed.WANDER
	await get_tree().physics_frame
	var ok := RagdollPool.of(self).shot_stagger(ped, Vector3(0, 0, -1), at0 + Vector3(0, 1.3, 0.1), at0 + Vector3(0, 1.5, 8))
	check(ok, "stagger: a surviving shot starts an active ragdoll")
	var min_p := INF
	var t := 0.0
	var back := false
	for i in 72 * 5:
		await get_tree().physics_frame
		t += DT
		if ped.has_node("PedRagdoll") and (ped.get_node("PedRagdoll") as PedRagdoll).is_live():
			min_p = minf(min_p, (ped.get_node("PedRagdoll") as PedRagdoll).root_position().y)
		if not ped.has_node("PedRagdoll") and ped.state != PedImpacts.KNOCKED:
			back = true
			break
	print("     stagger: lowest pelvis %.2f m, back to the population after %.1f s (state %d)" % [min_p - at0.y, t, ped.state])
	check(min_p - at0.y > 0.6, "stagger: stays on its feet (pelvis down to %.2f m)" % (min_p - at0.y))
	check(back, "stagger: then reacts (%.1f s)" % t)

## Frame cost (run with --fixed-fps 72 so the frames are not paced: a frame's wall time is its cost): a car driving
## past, then 3 ragdolls thrown beside it, then after they froze.
func _case_perf() -> void:
	await _clear_peds()
	var lane := Vector3(-600, 0, -600)
	cam.global_position = lane + Vector3(4, 1.7, 0)
	var car := GtaVehicle.new()
	add_child(car)
	car.spawn(_car_model())
	car.wait_for_ground = false
	car.global_position = lane + Vector3(-6, 0.6, 40)
	var peds: Array = []
	for i in 3:
		var p := _ped(lane + Vector3(i * 1.2, 0, 0))
		if p == null:
			return
		peds.append(p)
	for i in 60:
		await get_tree().physics_frame
	var holder := SpeedHolder.new()
	holder.car = car
	holder.v = 10.0
	holder.until_z = lane.z - 200.0
	add_child(holder)
	var base := await _frames(144)
	var pool := RagdollPool.of(self)
	for p in peds:
		pool.kill(p, Vector3.ZERO, Vector3(randf() - 0.5, 2.0, -8.0), (p as Node3D).global_position + Vector3.UP, 1.0, Vector3(3, 0, 0))
	var live := await _frames(108)
	var waited := 0
	while pool.count_live() > 0 and waited < 72 * 8:
		await get_tree().physics_frame
		waited += 1
	var after := await _frames(144)
	print("     perf (--fixed-fps 72: frame wall times): car only mean %.2f / max %.2f ms; + 3 live ragdolls mean %.2f / max %.2f ms; frozen mean %.2f / max %.2f ms; settled after %.1f s" % [
		base.x, base.y, live.x, live.y, after.x, after.y, (108 + waited) * DT])
	check(live.x - base.x < 3.0, "perf: 3 live ragdolls add under 3 ms a frame on the desktop proxy (+%.2f ms)" % (live.x - base.x))
	check(after.x - base.x < 0.5, "perf: frozen bodies cost nothing (+%.2f ms)" % (after.x - base.x))
	holder.queue_free()
	car.queue_free()

## Mean and max wall time (ms) of n frames.
func _frames(n: int) -> Vector2:
	var t_prev := Time.get_ticks_usec()
	var sum := 0.0
	var mx := 0.0
	for i in n:
		await get_tree().process_frame
		var t := Time.get_ticks_usec()
		var ms := (t - t_prev) / 1000.0
		t_prev = t
		sum += ms
		mx = maxf(mx, ms)
	return Vector2(sum / n, mx)

func _case_dodge() -> void:
	await _clear_peds()
	var lane := Vector3(0, 0, -600)
	cam.global_position = lane + Vector3(4, 1.7, 0)
	var ped := _ped(lane + Vector3(0.6, 0, 0), 0.0)
	if ped == null:
		return
	ped.state = AmbientPed.WANDER
	impacts.dodge_chance = 1.0
	var car := GtaVehicle.new()
	add_child(car)
	car.spawn(_car_model())
	car.wait_for_ground = false
	car.global_position = lane + Vector3(0, 0.6, 30)
	for i in 20:
		await get_tree().physics_frame
	var holder := SpeedHolder.new()
	holder.car = car
	holder.v = 12.0
	holder.until_z = lane.z - 50.0
	add_child(holder)
	var dodged := false
	var hits0 := int(impacts.stats["hits"])
	for i in 72 * 5:
		await get_tree().physics_frame
		if ped.state == PedImpacts.DODGE:
			if OS.get_environment("QC_TEST_DBG") == "1" and (not dodged or i % 9 == 0):
				var rb := ped.skeleton.find_bone("SKEL_ROOT")
				var w := ped.skeleton.global_transform * ped.skeleton.get_bone_global_pose(rb).origin
				print("     dodge t %.2f: clip %s at %.2f, root %s, node %s, car z %.1f" % [i * DT, ped.clip, ped.player.current_animation_position, w - lane, ped.global_position - lane, car.global_position.z - lane.z])
			dodged = true
	print("     dodge: dives %d, hits %d" % [int(impacts.stats["dodges"]), int(impacts.stats["hits"])])
	check(dodged and int(impacts.stats["dodges"]) >= 1, "dodge: the ped in the car's path dives (move_avoidance@generic_m)")
	check(int(impacts.stats["hits"]) == hits0, "dodge: the dive carries it clear of the car (hits %d)" % (int(impacts.stats["hits"]) - hits0))
	check(ped.clip.begins_with("get_up") or ped.state in [AmbientPed.AWAY, PedReactions.REACT], "dodge: then it gets up (%s)" % ped.clip)
	impacts.dodge_chance = 0.0
	holder.queue_free()
	car.queue_free()

## Holds a car's speed down -Z until its front passes until_z (then lets it coast).
class SpeedHolder extends Node:
	var car: GtaVehicle
	var v := 10.0
	var until_z := 0.0
	var released := false
	var v_at_release := 0.0
	func _ready() -> void:
		process_physics_priority = -10
	func _physics_process(_d: float) -> void:
		if released or not is_instance_valid(car):
			return
		if car.global_position.z + car.hull_min.z < until_z + 0.4:
			released = true
			v_at_release = car.linear_velocity.length()
			return
		var lv := car.linear_velocity
		car.linear_velocity = Vector3(0, lv.y, -v)
