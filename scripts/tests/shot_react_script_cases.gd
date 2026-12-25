extends Node
## The cases of test_shot_react_script.gd. Every answer a script can ask for is asked through the natives themselves
## (the GDScript VM's table), every pose is the one drawn (the skeleton after its modifiers). Written before the work.
## Changed once after that, with round 2 of the reactions (a death is the game's clip with its root motion or a ragdoll:
## `falls` counts both; `follow` measures the clips' own way apart; `way`, `out` and the head shots in `takeover` and `crowd` are new; no limit was moved).
##
##   idle      nobody shot: nothing made, nothing stepping
##   live      shot, lives: reacts, IS_PED_RAGDOLL while the physics has it, back in its behaviour, no jump
##   dead      chest / head / leg x pistol / rifle / shotgun: the script's answers in the very frame of the shot, the fall,
##             the corpse 35 s later, the second bullet into it
##   records   source / cause of death, kills, damaged-by, gun, hook: the same with and without the body
##   follow    GET_ENTITY_COORDS and the bone natives follow the body
##   flags     the ragdoll natives and flags, invincible
##   places    vehicle, attached, frozen, scene, clip, climb, hidden, in the air, no floor, animal: the clips
##   tasks     goto, route, sequence, fight, follow-the-leader go on after it
##   takeover  the script moves / poses / clears / attaches / hides it during the reaction
##   deletion  deleted or let go during the fall, in the wait for its body, with the host
##   crowd     more than the pool holds; out of its range
##   chain     killed while it staggers (bullet, SET_ENTITY_HEALTH), revived
##   npc       a script ped's rounds
##   switch    a player switch into one that is staggering
##   way       a death moves the body along the shot, near and far, not through a wall
##   out       how long a wounded one is out of its task
##   queue     killed by any route while it waits for its body: it dies, and does not get up
##   owner     nobody else decides about it from the hit to the hand-back; then its walk is a walk
##   edge      shot over an edge: down on the ground below, dead or alive
##   part      a second round is counted where the body is, not where the clip has it
##   again     shot while it gets up; nothing left on its skeleton afterwards, however it ended
##             (the last five: the kinds of fault the review of round 2 found, 12-24)

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const NativesWaypoints := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
const Climb := preload("res://scripts/script_vm/climb.gd")
const FIXTURES := "res://scripts/script_vm/tests/fixtures"
const FLOOR_Z := 30.0
const ROOT_Z := 31.0
const DT := 1.0 / 72.0
const BONES := ["SKEL_Pelvis", "SKEL_Spine3", "SKEL_Head", "SKEL_L_Hand", "SKEL_R_Hand", "SKEL_L_Foot", "SKEL_R_Foot"]
const GROUPS := ["idle", "live", "dead", "records", "follow", "flags", "places", "tasks", "takeover", "deletion", "crowd",
	"chain", "npc", "switch", "way", "out", "queue", "owner", "edge", "part", "again"]

static var MODEL := OS.get_environment("QC_SRS_PED") if OS.has_environment("QC_SRS_PED") else "g_m_y_mexgoon_01"

var fails := 0
var checks := 0
var old := false              ## the clips of 0.1
var host: ScriptHost
var player: Node3D
var cam: Camera3D
var lane := 0
var made: Array[int] = []

func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)
	elif OS.get_environment("QC_SRS_VERBOSE") == "1":
		print("ok   ", what)

## A check that only holds when bodies react.
func body(ok: bool, what: String) -> void:
	if not old:
		check(ok, what)

func run() -> int:
	old = OS.get_environment("QC_OLD_SHOT_REACT") == "1" or OS.get_environment("QC_OLD_SHOT_REACT_SCRIPT") == "1"
	if not ScriptPed.exists(MODEL) or not PedRagdoll.available() or not WeaponData.exists("WEAPON_PISTOL"):
		print("skip  shot reactions of mission peds (peds / ragdolls / weapons not exported)")
		return 0
	await _stage()
	var only := OS.get_environment("QC_SRS_ONLY")
	for g: String in GROUPS:
		if only == "" or g in only.split(","):
			var n := fails
			await call("_case_" + g)
			await _clear()
			print("[srs] %-9s %d failed" % [g, fails - n])
	print("[srs] %d checks, %d failed (%s)" % [checks, fails, "clips of 0.1" if old else "bodies"])
	return fails

func _stage() -> void:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	cs.shape = box
	b.add_child(cs)
	add_child(b)
	b.global_position = NativesWorld.to_godot(0, 0, FLOOR_Z - 0.5)
	cam = Camera3D.new()
	add_child(cam)
	cam.current = true
	player = Node3D.new()
	add_child(player)
	player.global_position = NativesWorld.to_godot(0, 0, FLOOR_Z)
	host = ScriptHost.new(false, FIXTURES)
	host.story_log = false
	host.read_input = false
	host.player = player
	host.player_model = "player_zero"
	add_child(host)
	host.set_process(false)
	host.install_natives()
	host.player_handle()
	CombatClips.warm()
	var t := 0
	while not ScriptPed.prefetch(MODEL) and t < 2000:
		t += 1
		await get_tree().process_frame
	ClipDicts.request("dam_ko@shot")
	ClipDicts.request("weapons@pistol@")
	while not (ClipDicts.ready("dam_ko@shot") and ClipDicts.ready("weapons@pistol@")) and t < 4000:
		t += 1
		await get_tree().process_frame
	host.set_process(true)
	await ticks(20)

func ticks(n: int) -> void:
	for i in n:
		await get_tree().process_frame

func nat(name: String, args: Array) -> Variant:
	return host.vm.natives[name].call(host.vm, null, args)

func f(x: float) -> Variant:
	return host.vm.f32(x)

func coords(h: int) -> Vector3:
	var g: Array = nat("GET_ENTITY_COORDS", [h, 1])
	return Vector3(g[0], g[1], g[2])

func set_coords(h: int, p: Vector3) -> void:
	nat("SET_ENTITY_COORDS", [h, f(p.x), f(p.y), f(p.z), 1, 0, 0, 1])

## Every "is it dead" answer: [IS_ENTITY_DEAD, IS_PED_INJURED, IS_PED_DEAD_OR_DYING, IS_PED_FATALLY_INJURED].
func dead_answers(h: int) -> Array:
	return [nat("IS_ENTITY_DEAD", [h, 0]), nat("IS_PED_INJURED", [h]), nat("IS_PED_DEAD_OR_DYING", [h, 1]), nat("IS_PED_FATALLY_INJURED", [h])]

func sped(h: int) -> ScriptPed:
	return host.entity(h) as ScriptPed

## A mission ped on its own spot, 14 m from the last one, facing the player's side (GTA +y); the camera by it.
func ped(gta := Vector3.INF, model := MODEL) -> int:
	lane += 1
	var at := gta if gta != Vector3.INF else Vector3(-300.0 + (lane % 40) * 14.0, 40.0 * (lane / 40), ROOT_Z)
	var p := ScriptPed.new()
	p.setup(model)
	add_child(p)
	var h := host.register_entity(p, "ped", YscVm.wrap32(YscVm.joaat(model)))
	host.move_entity(h, NativesWorld.to_godot(at.x, at.y, at.z))
	made.append(h)
	look(h)
	return h

func look(h: int) -> void:
	var c := host.entity(h).global_position
	cam.global_position = c + Vector3(5, 1.6, 1)
	cam.look_at(c + Vector3.UP)

func _clear() -> void:
	for h in made:
		if host.entity(h) != null:
			host.delete_entity(h)
	made.clear()
	await ticks(4)

## The drawn pose (after the modifiers), kept by the skeleton's own signal.
class Watch extends Node:
	var sp: ScriptPed
	var sk: Skeleton3D
	var cur := {}
	var prev := {}
	var pop := 0.0            ## the worst change of a bone's speed between two frames (m a frame)
	var low := INF
	func start(p: ScriptPed) -> void:
		sp = p
		sk = p.skeleton
		process_priority = 1000
		sk.skeleton_updated.connect(grab)
		grab()
	func grab() -> void:
		if not is_instance_valid(sk) or not sk.is_inside_tree():
			return
		for b: String in BONES:
			cur[b] = sk.global_transform * sk.get_bone_global_pose(sk.find_bone(b)).origin
	func at(b: String) -> Vector3:
		return cur[b]
	var _d := {}
	func _process(_dt: float) -> void:
		for b: String in BONES:
			var c: Vector3 = cur[b]
			if prev.has(b):
				var d: Vector3 = c - prev[b]
				if _d.has(b):
					pop = maxf(pop, (d - (_d[b] as Vector3)).length())
				_d[b] = d
			prev[b] = c
			low = minf(low, c.y)

func watch(h: int) -> Watch:
	var w := Watch.new()
	add_child(w)
	w.start(sped(h))
	return w

## One pull of the trigger at bone `bone` of the ped from `side` (Godot, level) 6 m away: the player's own path.
func fire(h: int, bone := "SKEL_Spine3", weapon := "WEAPON_PISTOL", side := Vector3(0, 0, -1)) -> Dictionary:
	var sk := sped(h).skeleton
	var aim := sk.global_transform * sk.get_bone_global_pose(sk.find_bone(bone)).origin
	if bone == "SKEL_Head":
		aim += Vector3(0, 0.07, 0)
	return fire_at(aim, weapon, side)

func fire_at(aim: Vector3, weapon := "WEAPON_PISTOL", side := Vector3(0, 0, -1)) -> Dictionary:
	var from := aim + side.normalized() * 6.0
	var info := WeaponData.get_info(weapon)
	host.entity_state(host.player_handle())["weapon"] = YscVm.wrap32(YscVm.joaat(weapon.to_lower()))
	var first := {}
	for i in maxi(1, int(info.get("bullets_in_batch", 1))):
		var d := (aim - from).normalized()
		if i > 0:
			d = d.rotated(Vector3.UP, 0.01 * (i % 3 - 1)).rotated(Vector3.RIGHT, 0.01 * (i % 2))
		var r := CombatHits.shoot(player, from, d, info)
		if i == 0:
			first = r
	return first

func weak(h: int) -> void:
	host.entity(h).set_meta("qc_health", 101.0)

func strong(h: int) -> void:
	host.entity(h).set_meta("qc_health", 100000.0)

## The physics has the ped's body now / a frozen or live body is on it.
func rag(h: int) -> PedRagdoll:
	var n := host.entity(h)
	if n == null:
		return null
	for r in n.find_children("PedRagdoll", "", true, false):
		if not r.is_queued_for_deletion():
			return r as PedRagdoll
	return null

func simulating(h: int) -> bool:
	var r := rag(h)
	return r != null and r.sim != null

## The body falls: by its bodies, or by the dying clip with its own way (not 0.1's clip on the spot).
func falls(h: int) -> bool:
	if simulating(h):
		return true
	for d in host.entity(h).find_children("DeathDriver", "", true, false):
		if (d as CombatDeath.DeathDriver).left > 0.0 and (d as CombatDeath.DeathDriver).dir != Vector3.ZERO:
			return true
	return false

func pelvis_h(w: Watch) -> float:
	return w.at("SKEL_Pelvis").y - FLOOR_Z

## Waits until the ped is its own again (or `limit` s); the seconds it took.
func until_back(h: int, limit := 9.0) -> float:
	var n := 0
	while n < int(limit * 72.0):
		await get_tree().process_frame
		n += 1
		if host.entity(h) == null or n > 3 and rag(h) == null and int(nat("IS_PED_RAGDOLL", [h])) == 0 and not host.entity_state(h).has("body"):
			break
	return n * DT

# --- the cases ---------------------------------------------------------------------------------------------------

func _case_idle() -> void:
	var hs: Array[int] = []
	for i in 6:
		hs.append(ped())
	var kids := 0
	for h in hs:
		kids += host.entity(h).get_child_count()
	await ticks(72)
	var now := 0
	for h in hs:
		now += host.entity(h).get_child_count()
		check(rag(h) == null and not host.entity_state(h).has("body"), "idle: nothing made on a ped nobody shot")
	check(now == kids, "idle: no node added (%d -> %d)" % [kids, now])

func _case_live() -> void:
	for c: Array in [["SKEL_Spine3", "WEAPON_PISTOL", Vector3(0, 0, -1)], ["SKEL_Spine1", "WEAPON_CARBINERIFLE", Vector3(0, 0, -1)],
			["SKEL_R_Calf", "WEAPON_PISTOL", Vector3(0, 0, -1)], ["SKEL_Spine3", "WEAPON_PISTOL", Vector3(1, 0, 0)],
			["SKEL_Spine3", "WEAPON_PISTOL", Vector3(0, 0, 1)]]:
		var name := "live %s %s %s" % [c[0], c[1], c[2]]
		var h := ped()
		await ticks(12)
		strong(h)
		var w := watch(h)
		await ticks(6)
		var b0: Vector3 = w.at(c[0]) if BONES.has(c[0]) else w.at("SKEL_Spine3")
		check(int(nat("IS_PED_RAGDOLL", [h])) == 0, name + ": no ragdoll before the shot")
		var res := fire(h, c[0], c[1], c[2])
		check(str(res.get("kind", "")) == "ped", name + ": the bullet meets the ped")
		await ticks(3)
		body(simulating(h), name + ": its body reacts")
		body(int(nat("IS_PED_RAGDOLL", [h])) == 1, name + ": IS_PED_RAGDOLL while the physics has it")
		await ticks(12)
		var b1: Vector3 = w.at(c[0]) if BONES.has(c[0]) else w.at("SKEL_Spine3")
		body(b0.distance_to(b1) > 0.04, name + ": it moves with the bullet (%.1f cm)" % (b0.distance_to(b1) * 100.0))
		check(dead_answers(h) == [0, 0, 0, 0], name + ": alive to the script")
		var s: float = await until_back(h)
		check(s < 8.9, name + ": its own again (%.1f s)" % s)
		await ticks(20)
		check(host.entity(h) == sped(h) and int(nat("DOES_ENTITY_EXIST", [h])) == 1, name + ": the handle holds")
		check(pelvis_h(w) > 0.7, name + ": on its feet (%.2f m)" % pelvis_h(w))
		check(w.pop < 0.12, name + ": no jump (%.1f cm)" % (w.pop * 100.0))
		check(absf(coords(h).z - ROOT_Z) < 0.06, name + ": its root at standing height (%.2f)" % (coords(h).z - ROOT_Z))
		check(int(nat("IS_PED_RAGDOLL", [h])) == 0, name + ": IS_PED_RAGDOLL off again")
		w.queue_free()

func _case_dead() -> void:
	var linger: Array = []
	for c: Array in [["SKEL_Spine3", "WEAPON_PISTOL"], ["SKEL_Head", "WEAPON_PISTOL"], ["SKEL_R_Calf", "WEAPON_CARBINERIFLE"],
			["SKEL_Spine3", "WEAPON_PUMPSHOTGUN"]]:
		var name := "dead %s %s" % c
		var h := ped()
		await ticks(12)
		weak(h)
		var w := watch(h)
		await ticks(4)
		check(dead_answers(h) == [0, 0, 0, 0], name + ": alive before")
		fire(h, c[0], c[1])
		# (no frame in between: a script asking in this frame has the answer it had in 0.1)
		check(dead_answers(h) == [1, 1, 1, 1], name + ": dead to the script in the frame of the shot %s" % str(dead_answers(h)))
		check(int(nat("GET_ENTITY_HEALTH", [h])) < 100, name + ": its health says so")
		check(int(nat("GET_PED_SOURCE_OF_DEATH", [h])) == host.player_handle(), name + ": killed by the player")
		check(host.combat.is_dead(h), name + ": dead to the host")
		await ticks(4)
		body(falls(h), name + ": it falls as a body")
		body(int(nat("IS_PED_RAGDOLL", [h])) == 1, name + ": IS_PED_RAGDOLL as it falls")
		if c[0] == "SKEL_Head":
			await ticks(68)
			body(pelvis_h(w) < 0.45, name + ": limp at once: down after 1 s (%.2f m)" % pelvis_h(w))
		await ticks(72 * 7)
		body(pelvis_h(w) < 0.4 and w.at("SKEL_Head").y - FLOOR_Z < 0.6, name + ": lies (pelvis %.2f head %.2f)" % [pelvis_h(w), w.at("SKEL_Head").y - FLOOR_Z])
		check(w.low > FLOOR_Z - 0.12, name + ": not through the floor (%.2f)" % (w.low - FLOOR_Z))
		body(not falls(h) and not host.entity_state(h).has("body"), name + ": at rest, nothing left running")
		check(host.entity_state(h).get("tasks", []).is_empty(), name + ": no tasks")
		linger.append([h, w, name, coords(h), w.at("SKEL_Head")])
	await ticks(72 * 32)
	for l: Array in linger:
		var h: int = l[0]
		var w: Watch = l[1]
		check(host.entity(h) != null and is_instance_valid(host.entity(h)) and int(nat("DOES_ENTITY_EXIST", [h])) == 1, str(l[2]) + ": the corpse is still the script's after 35 s")
		if host.entity(h) == null:
			continue
		check(dead_answers(h) == [1, 1, 1, 1], str(l[2]) + ": still dead")
		check((l[3] as Vector3).distance_to(coords(h)) < 0.05 and (l[4] as Vector3).distance_to(w.at("SKEL_Head")) < 0.05, str(l[2]) + ": it lies as it lay")
	# a bullet into the corpse: no second death
	var h0: int = linger[0][0]
	if host.entity(h0) != null:
		look(h0)
		var k: int = host.combat.stats.kills
		var hp0: Variant = host.entity(h0).get_meta("qc_health")
		var res := fire_at((linger[0][1] as Watch).at("SKEL_Pelvis"))
		body(bool(res.get("corpse", false)), "dead: the corpse takes another bullet")
		await ticks(6)
		check(host.combat.stats.kills == k and host.entity(h0).get_meta("qc_health") == hp0, "dead: no second death, no more damage")
		await ticks(72 * 4)
		check(host.entity(h0) != null and dead_answers(h0) == [1, 1, 1, 1], "dead: the corpse stays")
		body(not simulating(h0), "dead: and lies still again")
	for l: Array in linger:
		(l[1] as Node).queue_free()

func _case_records() -> void:
	var h := ped()
	var gun := YscVm.wrap32(YscVm.joaat("weapon_pistol"))
	host.entity_state(h)["weapon"] = gun
	host.combat.arm(h)
	await ticks(20)
	var had: bool = host.entity_state(h).has("gun_node")
	check(had, "records: it holds its gun")
	var k: int = host.combat.stats.kills
	strong(h)
	fire(h)
	await ticks(30)
	check(host.combat.stats.kills == k and not host.entity_state(h).has("death"), "records: a wound is no kill")
	check(host.entity_state(h).has("gun_node") and is_instance_valid(host.entity_state(h)["gun_node"]), "records: it keeps its gun")
	await until_back(h)
	weak(h)
	var before: Dictionary = (host.entity_state(h).get("damaged_by", {}) as Dictionary).duplicate()
	var frame: int = host.vm.frame
	fire(h)
	var st: Dictionary = host.entity_state(h)
	check(host.combat.stats.kills == k + 1, "records: one kill")
	check(int(st["death"]["source"]) == host.player_handle() and int(st["death"]["weapon"]) == gun and int(st["death"]["frame"]) == frame, "records: who, what and when")
	check(int(nat("GET_PED_CAUSE_OF_DEATH", [h])) == gun, "records: GET_PED_CAUSE_OF_DEATH")
	check(st.get("damaged_by", {}) == before, "records: damaged-by as in 0.1")
	check(not st.has("gun_node"), "records: the gun leaves its hand")
	check(not st.has("combat") and not st.has("move"), "records: no fight, no walk")
	await ticks(72)
	check(host.combat.stats.kills == k + 1, "records: still one kill")
	# a script ped's damage keeps its record
	var a := ped()
	var b := ped(coords(a) + Vector3(0, 6, 0))
	await ticks(10)
	host.combat.damage(b, 20.0, a, gun)
	check(int(nat("HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", [b, a, 1])) == 1 and int(nat("HAS_ENTITY_BEEN_DAMAGED_BY_ANY_PED", [b])) == 1
		and int(nat("HAS_PED_BEEN_DAMAGED_BY_WEAPON", [b, gun, 0])) == 1, "records: damaged by a ped, with its weapon")
	host.combat.damage(b, 500.0, a, gun)
	check(int(nat("GET_PED_SOURCE_OF_DEATH", [b])) == a and dead_answers(b) == [1, 1, 1, 1], "records: killed by a ped, at once")

func _case_follow() -> void:
	for dead in [false, true]:
		var name := "follow %s" % ("dead" if dead else "live")
		var h := ped()
		await ticks(12)
		if dead:
			weak(h)
		else:
			strong(h)
		var w := watch(h)
		await ticks(2)
		fire(h, "SKEL_Spine3", "WEAPON_CARBINERIFLE")
		var worst := 0.0
		var worst_clip := 0.0
		var wz := 0.0
		var wb := 0.0
		var step := 0.0
		var last := coords(h)
		var head := EntityBonesOf.bone_index(host, h, "SKEL_Head")
		for i in 72 * 5:
			await get_tree().process_frame
			var c := coords(h)
			var p: Array = NativesWorld.to_gta(w.at("SKEL_Pelvis"))
			var off := Vector2(c.x - float(p[0]), c.y - float(p[1])).length()
			# (round 2's clips, the dying one and the get-up, carry the hips away from their own mover, as the game's do)
			if simulating(h):
				worst = maxf(worst, off)
			else:
				worst_clip = maxf(worst_clip, off)
			wz = maxf(wz, absf(c.z - ROOT_Z))
			step = maxf(step, c.distance_to(last))
			last = c
			wb = maxf(wb, EntityBonesOf.bone_world(host, h, head).origin.distance_to(w.at("SKEL_Head")))
		body(worst < 0.35, name + ": GET_ENTITY_COORDS stays with the hips (%.2f m)" % worst)
		body(worst_clip < 0.8, name + ": and near them in the clips (%.2f m)" % worst_clip)
		check(wz < 0.25, name + ": at the height scripts know (%.2f m)" % wz)
		check(step < 0.3, name + ": never jumps (%.2f m in a frame)" % step)
		check(wb < 0.2, name + ": a bone asked for is where it is drawn (%.2f m)" % wb)
		w.queue_free()

const EntityBonesOf := preload("res://scripts/script_vm/entity_bones.gd")

## Shot dead and shot alive where the rules keep it on clips: the script's answers and clip as in 0.1.
func _clips_only(name: String, setup: Callable, live := true, dead := true) -> void:
	for kill in ([false] if live else []) + ([true] if dead else []):
		var n := "%s, %s" % [name, "killed" if kill else "lives"]
		var h := ped()
		await ticks(8)
		setup.call(h)
		await ticks(3)
		if kill:
			weak(h)
		else:
			strong(h)
		fire(h)
		check(dead_answers(h) == ([1, 1, 1, 1] if kill else [0, 0, 0, 0]), n + ": the script's answers")
		var any := false
		for i in 40:
			await get_tree().process_frame
			any = any or rag(h) != null
		check(not any, n + ": no body")
		check(int(nat("IS_PED_RAGDOLL", [h])) == 0, n + ": IS_PED_RAGDOLL 0")
		if kill:
			var a: Array = host.entity_state(h).get("anim", [])
			check(a.size() >= 2 and a[0] == "dam_ko@shot", n + ": the death clip %s" % str(a))
		host.delete_entity(h)
		await ticks(2)

func flag(h: int, key: String, v: int) -> void:
	nat(key, [h, v])

func _case_flags() -> void:
	await _clips_only("SET_PED_CAN_RAGDOLL 0", func(h: int) -> void: flag(h, "SET_PED_CAN_RAGDOLL", 0))
	await _clips_only("config flag 107 (no ragdoll from bullets)", func(h: int) -> void: nat("SET_PED_CONFIG_FLAG", [h, 107, 1]))
	await _clips_only("ragdoll blocking flag 1 (bullets)", func(h: int) -> void: nat("SET_RAGDOLL_BLOCKING_FLAGS", [h, 1]))
	for c: Array in [["SET_PED_CAN_RAGDOLL 0 then 1", func(h: int) -> void:
				flag(h, "SET_PED_CAN_RAGDOLL", 0)
				flag(h, "SET_PED_CAN_RAGDOLL", 1)],
			["SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT 0 (a bump, not a bullet)", func(h: int) -> void: flag(h, "SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT", 0)],
			["blocking flag 16 (the player's bump)", func(h: int) -> void: nat("SET_RAGDOLL_BLOCKING_FLAGS", [h, 16])],
			["blocking flag 1 cleared", func(h: int) -> void:
				nat("SET_RAGDOLL_BLOCKING_FLAGS", [h, 17])
				nat("CLEAR_RAGDOLL_BLOCKING_FLAGS", [h, 1])],
			["config flag 107 off", func(h: int) -> void: nat("SET_PED_CONFIG_FLAG", [h, 107, 0])],
			["SET_PED_SUFFERS_CRITICAL_HITS 0", func(h: int) -> void: flag(h, "SET_PED_SUFFERS_CRITICAL_HITS", 0)]]:
		var h := ped()
		await ticks(8)
		(c[1] as Callable).call(h)
		strong(h)
		fire(h)
		await ticks(4)
		body(simulating(h), "flags: %s: it reacts" % c[0])
		check(dead_answers(h) == [0, 0, 0, 0], "flags: %s: alive" % c[0])
		host.delete_entity(h)   # (the pool holds four)
		await ticks(3)
	# invincible: no damage, no reaction, whatever hits it
	var i := ped()
	await ticks(8)
	nat("SET_ENTITY_INVINCIBLE", [i, 1])
	weak(i)
	fire(i, "SKEL_Head")
	await ticks(6)
	check(float(host.entity(i).get_meta("qc_health")) == 101.0 and dead_answers(i) == [0, 0, 0, 0], "flags: invincible: unhurt")
	check(rag(i) == null and int(nat("IS_PED_RAGDOLL", [i])) == 0, "flags: invincible: no reaction")
	nat("SET_ENTITY_INVINCIBLE", [i, 0])
	fire(i)
	check(dead_answers(i) == [1, 1, 1, 1], "flags: invincible off: it dies")

## A clip dictionary and clip of the export for scenes and clip tasks: the pistol aim loop, always there.
const CLIP := ["weapons@pistol@", "aim_med_loop"]

func _scene_on(h: int, flags: int, rbf: int) -> int:
	var c := coords(h)
	var sid: int = int(nat("CREATE_SYNCHRONIZED_SCENE", [f(c.x), f(c.y), f(c.z), f(0.0), f(0.0), f(0.0), 2]))
	host.scenes[sid]["looped"] = true
	# (TASK_SYNCHRONIZED_SCENE's own strings live in the VM's memory: the host's call and what the native keeps)
	host.scene_add_ped(sid, h, CLIP[0], CLIP[1])
	host.entity_state(h)["scene_flags"] = [flags, rbf]
	return sid

func _case_places() -> void:
	await _clips_only("in a vehicle", func(h: int) -> void:
		var v := Node3D.new()
		add_child(v)
		v.global_position = host.entity(h).global_position
		var vh := host.register_entity(v, "vehicle", 1)
		made.append(vh)
		host.entity_state(h)["vehicle"] = vh
		host.entity_state(h)["seat"] = 0)
	await _clips_only("attached", func(h: int) -> void:
		var o := Node3D.new()
		add_child(o)
		o.global_position = host.entity(h).global_position
		var oh := host.register_entity(o, "object", 1)
		made.append(oh)
		nat("ATTACH_ENTITY_TO_ENTITY", [h, oh, -1, f(0.0), f(0.0), f(1.0), f(0.0), f(0.0), f(0.0), 0, 0, 0, 0, 2, 1, 0]))
	await _clips_only("frozen", func(h: int) -> void: nat("FREEZE_ENTITY_POSITION", [h, 1]))
	await _clips_only("a scene, bullets blocked", func(h: int) -> void: _scene_on(h, 0, 1))
	await _clips_only("a scene not to be interrupted", func(h: int) -> void: _scene_on(h, 4, 0))
	await _clips_only("a scene", func(h: int) -> void: _scene_on(h, 0, 0), true, false)
	await _clips_only("a clip task", func(h: int) -> void: host.play_anim(h, CLIP[0], CLIP[1], 1.0, -1, 1), true, false)
	await _clips_only("climbing", func(h: int) -> void:
		host.entity_state(h)["climb"] = {"steps": Climb.plan(2.0), "t": 0.0, "yaw": 0.0, "height": 2.0,
			"root": host.entity(h).global_position + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)}, false, true)
	# a living ped's scene and clip go on through a wound: the phase the script reads
	var a := ped()
	await ticks(8)
	host.play_anim(a, CLIP[0], CLIP[1], 1.0, -1, 1)
	host.entity_state(a)["anim_len"] = 4.0
	strong(a)
	await ticks(4)
	var p0 := host.anim_phase(a, CLIP[0], CLIP[1])
	fire(a)
	await ticks(36)
	var p1 := host.anim_phase(a, CLIP[0], CLIP[1])
	check(p0 >= 0.0 and p1 > p0 + 0.05, "places: the clip's phase runs on through a wound (%.2f -> %.2f)" % [p0, p1])
	check(NativesWaypoints.task_status(host, a, NativesWaypoints.TASK_PLAY_ANIM) == 1, "places: its clip task is still performing")
	# killed in a scene that may be interrupted, and in a clip task: a body
	for c: Array in [["a scene", func(h: int) -> void: _scene_on(h, 0, 0)], ["a scene that ends with death", func(h: int) -> void: _scene_on(h, 4 | 2048, 0)],
			["a clip task", func(h: int) -> void: host.play_anim(h, CLIP[0], CLIP[1], 1.0, -1, 1)]]:
		var h := ped()
		await ticks(8)
		(c[1] as Callable).call(h)
		await ticks(3)
		weak(h)
		fire(h)
		check(dead_answers(h) == [1, 1, 1, 1], "places: killed in %s: dead at once" % c[0])
		await ticks(4)
		body(falls(h), "places: killed in %s: it falls as a body" % c[0])
		check(host.anim_phase(h, CLIP[0], CLIP[1]) < 0.0, "places: killed in %s: that clip is over" % c[0])
	# not drawn, in the air over nothing, an animal
	var hid := ped()
	await ticks(6)
	nat("SET_ENTITY_VISIBLE", [hid, 0, 0])
	host.combat.damage(hid, 500.0, host.player_handle(), YscVm.wrap32(YscVm.joaat("weapon_pistol")))
	await ticks(6)
	check(rag(hid) == null and dead_answers(hid) == [1, 1, 1, 1], "places: a hidden ped has no body")
	var off := ped(Vector3(5000.0, 5000.0, ROOT_Z))
	await ticks(6)
	weak(off)
	fire(off)
	await ticks(30)
	check(rag(off) == null and dead_answers(off) == [1, 1, 1, 1] and coords(off).z > ROOT_Z - 0.5, "places: no floor under it: the clip, and it does not fall through the world")
	if ScriptPed.exists("a_c_chop"):
		var dog := ped(Vector3.INF, "a_c_chop")
		await ticks(20)
		weak(dog)
		host.combat.damage(dog, 500.0, host.player_handle(), YscVm.wrap32(YscVm.joaat("weapon_pistol")))
		await ticks(6)
		check(rag(dog) == null and dead_answers(dog) == [1, 1, 1, 1], "places: an animal has no human body")

func _case_tasks() -> void:
	# a walk
	var h := ped()
	await ticks(8)
	strong(h)
	var c := coords(h)
	var to := c + Vector3(0, 9, 0)
	nat("TASK_GO_STRAIGHT_TO_COORD", [h, f(to.x), f(to.y), f(to.z), f(1.0), 20000, f(40000.0), f(0.1)])
	await ticks(50)
	check(NativesWaypoints.task_status(host, h, NativesWaypoints.TASK_STRAIGHT) == 1, "tasks: walking")
	var c1 := coords(h)
	check(c1.distance_to(c) > 0.4, "tasks: it walks (%.1f m)" % c1.distance_to(c))
	fire(h)
	await ticks(5)
	body(NativesWaypoints.task_status(host, h, NativesWaypoints.TASK_STRAIGHT) == 2, "tasks: the walk is dormant while it reacts")
	check(host.entity_state(h).has("move"), "tasks: and not lost")
	await until_back(h)
	var n := 0
	while host.entity_state(h).has("move") and n < 72 * 15:
		await get_tree().process_frame
		n += 1
	check(Vector2(coords(h).x - to.x, coords(h).y - to.y).length() < 0.5 and NativesWaypoints.task_status(host, h, NativesWaypoints.TASK_STRAIGHT) == 7, "tasks: it arrives (%.2f m off)" % coords(h).distance_to(to))
	# a route: goes on from where it stands, without a jump
	var r := ped()
	await ticks(8)
	strong(r)
	var rc := coords(r)
	WaypointRoute.put("_srs_route", WaypointRoute.from_rows("_srs_route", [[rc.x, rc.y, FLOOR_Z, 0.0, 64, 0], [rc.x, rc.y + 14.0, FLOOR_Z, 0.0, 64, 0]], false))
	NativesWaypoints.start(host, r, ["waypoint", "_srs_route", 0, 0, -1])
	await ticks(60)
	check(host.entity_state(r).has("waypoint"), "tasks: on its route")
	fire(r, "SKEL_Spine3", "WEAPON_CARBINERIFLE", Vector3(1, 0, 0))
	var last := coords(r)
	var jump := 0.0
	n = 0
	while host.entity_state(r).has("waypoint") and n < 72 * 25:
		await get_tree().process_frame
		n += 1
		jump = maxf(jump, coords(r).distance_to(last))
		last = coords(r)
	check(jump < 0.3, "tasks: the route goes on without a jump (%.2f m)" % jump)
	check(Vector2(last.x - rc.x, last.y - rc.y - 14.0).length() < 0.4, "tasks: to its end (%.2f m off)" % Vector2(last.x - rc.x, last.y - rc.y - 14.0).length())
	# a sequence: the step it was on, then the next
	var q := ped()
	await ticks(8)
	strong(q)
	var qc := coords(q)
	var id := host.open_sequence()
	nat("TASK_GO_STRAIGHT_TO_COORD", [0, f(qc.x), f(qc.y + 4.0), f(qc.z), f(1.0), 20000, f(40000.0), f(0.1)])
	nat("TASK_GO_STRAIGHT_TO_COORD", [0, f(qc.x + 3.0), f(qc.y + 4.0), f(qc.z), f(1.0), 20000, f(40000.0), f(0.1)])
	host.close_sequence(id)
	nat("TASK_PERFORM_SEQUENCE", [q, id])
	await ticks(40)
	fire(q)
	await ticks(5)
	check(int(host.entity_state(q).get("sequence_step", -1)) == 0, "tasks: the sequence keeps its step")
	n = 0
	while int(host.entity_state(q).get("sequence_step", 0)) < 2 and n < 72 * 20:
		await get_tree().process_frame
		n += 1
	check(Vector2(coords(q).x - qc.x - 3.0, coords(q).y - qc.y - 4.0).length() < 0.5, "tasks: both steps done (%s)" % str(coords(q) - qc))
	# a fight: out of it while it reacts, then it shoots on
	var a := ped()
	var b := ped(coords(a) + Vector3(0, 9, 0))
	look(a)
	await ticks(8)
	host.entity(b).set_meta("qc_health", 1e9)
	strong(a)
	host.entity_state(a)["weapon"] = YscVm.wrap32(YscVm.joaat("weapon_pistol"))
	host.combat.arm(a)
	nat("TASK_COMBAT_PED", [a, b, 0, 16])
	await ticks(100)
	var s0: int = host.combat.stats.shots
	check(s0 > 0 and int(nat("IS_PED_IN_COMBAT", [a, b])) == 1, "tasks: it fights (%d rounds)" % s0)
	fire(a, "SKEL_Spine3", "WEAPON_PISTOL", Vector3(1, 0, 0))
	await ticks(3)
	var s1: int = host.combat.stats.shots
	await ticks(30)
	body(host.combat.stats.shots == s1, "tasks: no round while it staggers")
	check(int(nat("IS_PED_IN_COMBAT", [a, b])) == 1, "tasks: the fight is not lost")
	await until_back(a)
	var s2: int = host.combat.stats.shots
	await ticks(72 * 4)
	check(host.combat.stats.shots > s2, "tasks: it shoots on (%d -> %d)" % [s2, host.combat.stats.shots])
	# the player's companion follows on
	var g := ped(Vector3(0.0, -9.0, ROOT_Z))
	await ticks(4)
	strong(g)
	nat("SET_PED_AS_GROUP_MEMBER", [g, int(nat("GET_PLAYER_GROUP", [0]))])
	await ticks(20)
	fire(g, "SKEL_Spine3", "WEAPON_PISTOL", Vector3(1, 0, 0))
	await until_back(g)
	await ticks(72 * 8)
	check(coords(g).distance_to(coords(host.player_handle())) < 5.0, "tasks: the companion follows again (%.1f m)" % coords(g).distance_to(coords(host.player_handle())))

func _case_takeover() -> void:
	for mode: String in ["alive", "dying", "dying, head"]:
		var dead := mode != "alive"
		for c: Array in [
				["SET_ENTITY_COORDS", func(h: int, to: Vector3) -> void: set_coords(h, to)],
				["a clip task", func(h: int, _to: Vector3) -> void: host.play_anim(h, CLIP[0], CLIP[1], 1.0, -1, 1)],
				["a scene", func(h: int, _to: Vector3) -> void: _scene_on(h, 0, 0)],
				["CLEAR_PED_TASKS_IMMEDIATELY", func(h: int, _to: Vector3) -> void: nat("CLEAR_PED_TASKS_IMMEDIATELY", [h])],
				["ATTACH_ENTITY_TO_ENTITY", func(h: int, to: Vector3) -> void:
					var o := Node3D.new()
					add_child(o)
					o.global_position = NativesWorld.to_godot(to.x, to.y, to.z - 1.0)
					var oh := host.register_entity(o, "object", 1)
					made.append(oh)
					nat("ATTACH_ENTITY_TO_ENTITY", [h, oh, -1, f(0.0), f(0.0), f(1.0), f(0.0), f(0.0), f(0.0), 0, 0, 0, 0, 2, 1, 0])],
				["FREEZE_ENTITY_POSITION", func(h: int, _to: Vector3) -> void: nat("FREEZE_ENTITY_POSITION", [h, 1])],
				["SET_ENTITY_VISIBLE 0", func(h: int, _to: Vector3) -> void: nat("SET_ENTITY_VISIBLE", [h, 0, 0])]]:
			var name := "takeover %s, %s" % [c[0], mode]
			if dead and c[0] == "CLEAR_PED_TASKS_IMMEDIATELY":
				continue
			var h := ped()
			await ticks(8)
			if dead:
				weak(h)
			else:
				strong(h)
			fire(h, "SKEL_Head" if mode == "dying, head" else "SKEL_Spine3")
			await ticks(20)
			body(falls(h), name + ": it reacts")
			var to := coords(h) + Vector3(4, 3, 0)
			(c[1] as Callable).call(h, to)
			await ticks(3)
			check(not simulating(h), name + ": the physics lets go")
			check(int(nat("IS_PED_RAGDOLL", [h])) == 0, name + ": IS_PED_RAGDOLL off")
			if c[0] in ["SET_ENTITY_COORDS", "ATTACH_ENTITY_TO_ENTITY"]:
				check(coords(h).distance_to(to) < 0.15, name + ": it is where the script put it (%.2f m off)" % coords(h).distance_to(to))
			if c[0] in ["a clip task", "a scene"]:
				check(host.anim_phase(h, CLIP[0], CLIP[1]) >= 0.0, name + ": the clip plays")
			var c0 := coords(h)
			await ticks(72 * 2)
			check(not simulating(h) and coords(h).distance_to(c0) < 0.1, name + ": and it stays so (%.2f m)" % coords(h).distance_to(c0))
			check(not host.entity_state(h).has("body"), name + ": its tasks are its own")
			check(dead_answers(h) == ([1, 1, 1, 1] if dead else [0, 0, 0, 0]), name + ": the script's answers")
			host.delete_entity(h)

func _case_deletion() -> void:
	var pool := RagdollPool.of(self)
	for dead in [false, true]:
		for wait in [0, 1, 10, 60]:
			var name := "deletion %s after %d frames" % ["dying" if dead else "alive", wait]
			var h := ped()
			await ticks(8)
			var n := host.entity(h)
			if dead:
				weak(h)
			else:
				strong(h)
			fire(h)
			await ticks(wait)
			host.delete_entity(h)
			check(int(nat("DOES_ENTITY_EXIST", [h])) == 0 and dead_answers(h)[0] == 1, name + ": gone to the script")
			await ticks(6)
			check(not is_instance_valid(n), name + ": gone")
			check(pool.count_live() == 0 and pool._shot_queue.is_empty(), name + ": nothing left in the pool")
	# let go during the fall: it falls on, and stays while the player is by
	var l := ped()
	await ticks(8)
	weak(l)
	fire(l)
	await ticks(15)
	host.entity_state(l)["mission"] = false
	await ticks(72 * 8)
	check(host.entity(l) != null and dead_answers(l) == [1, 1, 1, 1], "deletion: let go during the fall, the body stays while the player is by")
	body(not simulating(l), "deletion: let go: it came to rest")
	# three shot in one frame (two wait for their bodies), all deleted at once
	var hs: Array[int] = []
	var at := coords(ped())
	for i in 3:
		hs.append(ped(at + Vector3(2.0 + i * 1.5, 0, 0)))
	await ticks(8)
	for h in hs:
		weak(h)
		fire(h)
	for h in hs:
		host.delete_entity(h)
	await ticks(8)
	check(pool.count_live() == 0 and pool._shot_queue.is_empty(), "deletion: three at once in the wait: nothing left")

func _case_crowd() -> void:
	var at := coords(ped()) + Vector3(0, 60, 0)
	var hs: Array[int] = []
	for i in 7:
		hs.append(ped(at + Vector3(i * 1.6, 0, 0)))
	look(hs[3])
	await ticks(10)
	for h in hs:
		weak(h)
		fire(h, "SKEL_Head")   # (a ragdoll each: the pool)
		check(dead_answers(h) == [1, 1, 1, 1], "crowd: dead at once")
	var most := 0
	for i in 72 * 7:
		await get_tree().process_frame
		var n := 0
		for h in hs:
			n += 1 if simulating(h) else 0
		most = maxi(most, n)
	check(most <= RagdollPool.MAX_LIVE, "crowd: at most %d bodies (%d)" % [RagdollPool.MAX_LIVE, most])
	body(most >= 3, "crowd: the near ones have them (%d)" % most)
	for h in hs:
		var sk := sped(h).skeleton
		var w := watch(h)
		var y := w.at("SKEL_Head").y - FLOOR_Z
		check(y < 0.75 and sk != null, "crowd: everyone lies (%.2f m)" % y)
		w.queue_free()
	# further than the pool looks
	var far := ped(at + Vector3(0, 100, 0))
	cam.global_position = host.entity(far).global_position + Vector3(40, 2, 0)
	await ticks(6)
	weak(far)
	fire(far)
	await ticks(20)
	check(rag(far) == null and (falls(far) if not old else str(host.entity_state(far).get("anim", [""])[0]) == "dam_ko@shot"), "crowd: 40 m from the camera: the death clip")
	var wound := ped(at + Vector3(20, 100, 0))
	cam.global_position = host.entity(wound).global_position + Vector3(40, 2, 0)
	await ticks(6)
	strong(wound)
	fire(wound)
	await ticks(10)
	check(rag(wound) == null and not host.entity_state(wound).has("body"), "crowd: 40 m away and alive: nothing")

func _case_chain() -> void:
	# killed by a second round while it staggers
	var h := ped()
	await ticks(8)
	strong(h)
	fire(h)
	await ticks(25)
	weak(h)
	var k: int = host.combat.stats.kills
	var w := watch(h)
	fire_at(w.at("SKEL_Spine3"))
	check(dead_answers(h) == [1, 1, 1, 1] and host.combat.stats.kills == k + 1, "chain: a second round kills it, once, at once")
	await ticks(72 * 7)
	body(pelvis_h(w) < 0.4 and not simulating(h), "chain: it lies (%.2f)" % pelvis_h(w))
	# killed while it gets up / hands back
	var g := ped()
	await ticks(8)
	strong(g)
	var wg := watch(g)
	fire(g)
	var n := 0
	while n < 72 * 8 and not (rag(g) != null and rag(g).sim == null):
		await get_tree().process_frame
		n += 1
		if old:
			break
	weak(g)
	fire_at(wg.at("SKEL_Spine3"))
	check(dead_answers(g) == [1, 1, 1, 1], "chain: killed in the hand-over: dead at once")
	await ticks(72 * 7)
	body(pelvis_h(wg) < 0.4, "chain: killed in the hand-over: it lies (%.2f)" % pelvis_h(wg))
	# the script kills it while it staggers
	var s := ped()
	await ticks(8)
	strong(s)
	var ws := watch(s)
	fire(s)
	await ticks(20)
	nat("SET_ENTITY_HEALTH", [s, 0, 0, 0])
	check(dead_answers(s) == [1, 1, 1, 1], "chain: SET_ENTITY_HEALTH 0 while it staggers: dead at once")
	await ticks(72 * 7)
	check(ws.at("SKEL_Head").y - FLOOR_Z < 0.75 and not simulating(s), "chain: and it lies (%.2f)" % (ws.at("SKEL_Head").y - FLOOR_Z))
	# the script kills one that was not shot: as in 0.1
	var q := ped()
	await ticks(8)
	nat("SET_ENTITY_HEALTH", [q, 0, 0, 0])
	await ticks(10)
	check(rag(q) == null and str(host.entity_state(q).get("anim", [""])[0]) == "dam_ko@shot", "chain: SET_ENTITY_HEALTH 0 alone: the death clip, no body")
	# back to life
	for wait in [20, 72 * 7]:
		var r := ped()
		await ticks(8)
		weak(r)
		fire(r)
		await ticks(wait)
		nat("SET_ENTITY_HEALTH", [r, 200, 0, 0])
		check(dead_answers(r) == [0, 0, 0, 0], "chain: revived after %d frames: alive" % wait)
		await ticks(3)
		check(not simulating(r) and not host.entity_state(r).has("body"), "chain: revived: no body holds it")
		var rc := coords(r)
		nat("TASK_GO_STRAIGHT_TO_COORD", [r, f(rc.x), f(rc.y + 3.0), f(rc.z), f(1.0), 20000, f(40000.0), f(0.1)])
		var wr := watch(r)
		await ticks(72 * 4)
		check(coords(r).y > rc.y + 2.4 and pelvis_h(wr) > 0.7, "chain: revived: it walks (%.1f m, hips %.2f)" % [coords(r).y - rc.y, pelvis_h(wr)])
		fire(r)
		check(dead_answers(r) == [0, 0, 0, 0] or float(host.entity(r).get_meta("qc_health")) < 100.0, "chain: revived: shot again")

func _case_npc() -> void:
	var gun := YscVm.wrap32(YscVm.joaat("weapon_pistol"))
	var a := ped()
	var b := ped(coords(a) + Vector3(0, 8, 0))
	await ticks(8)
	strong(b)
	host.combat.damage(b, 20.0, a, gun)
	await ticks(4)
	check(rag(b) == null and int(nat("IS_PED_RAGDOLL", [b])) == 0, "npc: another ped's round does not stagger a mission ped (we cannot see who may)")
	weak(b)
	host.combat.damage(b, 20.0, a, gun)
	check(dead_answers(b) == [1, 1, 1, 1], "npc: its lethal round kills at once")
	await ticks(4)
	body(falls(b), "npc: and the body falls")
	var c0 := coords(b)
	await ticks(72 * 5)
	body(coords(b).y > c0.y - 0.1, "npc: along the shot (%.2f m)" % (coords(b).y - c0.y))
	# damage that is no bullet: as in 0.1
	var d := ped()
	await ticks(8)
	nat("APPLY_DAMAGE_TO_PED", [d, 500, 1, 0, 0])
	await ticks(6)
	check(rag(d) == null and dead_answers(d) == [1, 1, 1, 1], "npc: APPLY_DAMAGE_TO_PED: the death clip")
	# the scripted player's round (ScriptCombat.damage from the player): as his gun's
	var e := ped()
	await ticks(8)
	strong(e)
	host.combat.damage(e, 20.0, host.player_handle(), gun)
	await ticks(4)
	body(simulating(e), "npc: the player's round through ScriptCombat.damage staggers it")

func _case_way() -> void:
	for c: Array in [["near", 5.0, false], ["far", 40.0, false], ["by a wall", 5.0, true]]:
		var name := "way %s" % c[0]
		var h := ped()
		await ticks(12)
		var c0 := coords(h)
		cam.global_position = host.entity(h).global_position + Vector3(float(c[1]), 1.6, 0)
		var wall: StaticBody3D = null
		if c[2]:
			wall = StaticBody3D.new()
			var cs := CollisionShape3D.new()
			var box := BoxShape3D.new()
			box.size = Vector3(4, 3, 0.4)
			cs.shape = box
			wall.add_child(cs)
			add_child(wall)
			wall.global_position = host.entity(h).global_position + Vector3(0, 1.5, 0.75)   # (its face 0.55 m behind the ped)
			await ticks(3)
		weak(h)
		var w := watch(h)
		var hip0: Vector3 = w.at("SKEL_Pelvis")
		fire(h)   # (from the front: Godot +z is the way)
		var most := -INF
		for i in 72 * 5:
			await get_tree().process_frame
			for b: String in BONES:
				most = maxf(most, w.at(b).z - hip0.z)
		var hip := w.at("SKEL_Pelvis").z - hip0.z
		body(coords(h).distance_to(c0) > 0.4 if not c[2] else true, name + ": GET_ENTITY_COORDS has moved (%.2f m)" % coords(h).distance_to(c0))
		body(hip > 0.8 if not c[2] else hip < 0.62, name + ": the hips lie %.2f m along the shot" % hip)
		body(Vector2(coords(h).x - c0.x, c0.y - coords(h).y - hip).length() < 0.6, name + ": the entity lies with its body (%.2f m)" % Vector2(coords(h).x - c0.x, c0.y - coords(h).y - hip).length())
		if c[2]:
			body(most < 0.75, name + ": not through it (%.2f m)" % most)
			wall.queue_free()
		w.queue_free()

func _case_out() -> void:
	var times: Array = []
	for c: Array in [["SKEL_Spine3", "WEAPON_PISTOL"], ["SKEL_Spine3", "WEAPON_PISTOL"], ["SKEL_Spine3", "WEAPON_PISTOL"], ["SKEL_Spine3", "WEAPON_CARBINERIFLE"],
			["SKEL_R_Calf", "WEAPON_PISTOL"], ["SKEL_Head", "WEAPON_PISTOL"], ["SKEL_Spine3", "WEAPON_PUMPSHOTGUN"]]:
		var h := ped()
		await ticks(8)
		strong(h)
		var p := coords(h)
		nat("TASK_GO_STRAIGHT_TO_COORD", [h, f(p.x), f(p.y + 30.0), f(p.z), f(1.0), 60000, f(40000.0), f(0.1)])
		await ticks(40)
		fire(h, c[0], c[1], Vector3(0, 0, -1))
		await ticks(2)
		var n := 2
		while n < 72 * 9 and NativesWaypoints.task_status(host, h, NativesWaypoints.TASK_STRAIGHT) != 1:
			await get_tree().process_frame
			n += 1
		times.append("%s %s %.1f" % [str(c[0]).trim_prefix("SKEL_"), str(c[1]).trim_prefix("WEAPON_"), n * DT])
		check(n * DT < 6.0, "out: %s %s: its walk goes on after %.1f s" % [c[0], c[1], n * DT])
		var q := coords(h)
		await ticks(72)
		check(coords(h).y > q.y + 0.8, "out: %s %s: and it walks (%.1f m in the next second)" % [c[0], c[1], coords(h).y - q.y])
		host.delete_entity(h)
		await ticks(3)
	print("[srs] out of its task (s): ", ", ".join(times))

func _case_switch() -> void:
	var h := ped(Vector3.INF, "player_one") if ScriptPed.exists("player_one") else ped()
	await ticks(20)
	strong(h)
	var c := coords(h)
	fire(h)
	await ticks(20)
	var was := host.player_handle()
	check(host.change_player_ped(h), "switch: into a staggering ped")
	await ticks(5)
	check(host.entity(h) == player and not host.entity_state(h).has("body"), "switch: the player is that ped, nothing of the body left")
	check(Vector2(coords(h).x - c.x, coords(h).y - c.y).length() < 2.5, "switch: where it stood")
	check(RagdollPool.of(self).count_live() == 0, "switch: no body simulates on")
	made.erase(h)
	made.append(was)
	await ticks(5)
	host.change_player_ped(was)
	made.erase(was)
	made.append(h)
	await ticks(5)

## Nothing of a reaction is left on the skeleton, and it is updated on a pose change only.
func clean(h: int) -> String:
	var sk := sped(h).skeleton
	for c in sk.get_children():
		if c is PhysicalBoneSimulator3D or c is RagdollBlend or c.name.begins_with("ShotFade"):
			return "left on it: " + c.name
	if sk.modifier_callback_mode_process != Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL:
		return "updated every frame"
	if sped(h).visual.top_level:
		return "its model hangs in the world"
	return ""

func _case_queue() -> void:
	for route: String in ["SET_ENTITY_HEALTH 0", "a blast", "APPLY_DAMAGE_TO_PED", "a round", "a ped's round"]:
		var a := ped()
		var b := ped(coords(a) + Vector3(2, 0, 0))
		await ticks(10)
		strong(a)
		strong(b)
		var w := watch(b)
		fire(a)
		fire(b)   # (one body a step: b waits)
		body(RagdollPool.of(self)._shot_queue.size() == 1, "queue: %s: it waits for its body" % route)
		match route:
			"SET_ENTITY_HEALTH 0":
				nat("SET_ENTITY_HEALTH", [b, 0, 0, 0])
			"a blast":
				CombatDeath.kill(host.entity(b), Vector3(0, 0, 1), "", "", true)
			"APPLY_DAMAGE_TO_PED":
				weak(b)
				nat("APPLY_DAMAGE_TO_PED", [b, 500, 1, 0, 0])
			"a round":
				weak(b)
				fire(b)
			_:
				weak(b)
				host.combat.damage(b, 50.0, a, YscVm.wrap32(YscVm.joaat("weapon_pistol")))
		check(dead_answers(b) == [1, 1, 1, 1], "queue: %s: dead at once" % route)
		var up := 0.0
		for i in 72 * 7:
			await get_tree().process_frame
			if i > 72 * 3:
				up = maxf(up, w.at("SKEL_Head").y - FLOOR_Z)
		check(up < 0.75, "queue: %s: it lies and stays down (head %.2f)" % [route, up])
		check(dead_answers(b) == [1, 1, 1, 1] and not host.entity_state(b).has("body"), "queue: %s: still dead, nothing running" % route)
		w.queue_free()
		host.delete_entity(a)
		host.delete_entity(b)
		await ticks(3)

func _case_owner() -> void:
	# a gunman shot down: from the hit until he has his own again he does not shoot, move or play a clip of the host's
	var a := ped()
	var b := ped(coords(a) + Vector3(0, 9, 0))
	look(a)
	await ticks(8)
	host.entity(b).set_meta("qc_health", 1e9)
	strong(a)
	host.entity_state(a)["weapon"] = YscVm.wrap32(YscVm.joaat("weapon_pistol"))
	host.combat.arm(a)
	nat("TASK_COMBAT_PED", [a, b, 0, 16])
	await ticks(60)
	fire(a, "SKEL_Spine3", "WEAPON_PUMPSHOTGUN", Vector3(1, 0, 0))
	await ticks(2)
	var s0: int = host.combat.stats.shots
	var lay := false
	var n := 0
	var w := watch(a)
	while host.entity_state(a).has("body") and n < 72 * 9:
		await get_tree().process_frame
		n += 1
		lay = lay or pelvis_h(w) < 0.4
		if host.combat.stats.shots != s0 and host.entity_state(a).has("body"):
			break
	body(lay, "owner: the gunman goes down")
	body(host.combat.stats.shots == s0, "owner: no round of his while he staggers, lies and gets up")
	check(not PedCombat.of(self).fighters.has(host.entity(a).get_node_or_null("ShotBody")), "owner: no ambient fight takes him")
	await ticks(72 * 4)
	check(host.combat.stats.shots > s0 and pelvis_h(w) > 0.7, "owner: he shoots on, on his feet")
	w.queue_free()
	# a walker: the walk that goes on is a walk (its feet swing past each other), not a glide
	var h := ped()
	await ticks(8)
	strong(h)
	var p := coords(h)
	nat("TASK_GO_STRAIGHT_TO_COORD", [h, f(p.x), f(p.y + 40.0), f(p.z), f(1.0), 90000, f(40000.0), f(0.1)])
	await ticks(40)
	fire(h, "SKEL_Spine3", "WEAPON_CARBINERIFLE")
	await until_back(h)
	await ticks(30)
	var v := watch(h)
	var lo := INF
	var hi := -INF
	for i in 90:
		await get_tree().process_frame
		var d: float = v.at("SKEL_L_Foot").z - v.at("SKEL_R_Foot").z
		lo = minf(lo, d)
		hi = maxf(hi, d)
	check(hi > 0.2 and lo < -0.2, "owner: it walks on with its walk clip (stride %.2f .. %.2f m)" % [lo, hi])
	v.queue_free()

func _case_edge() -> void:
	for c: Array in [["dead", "SKEL_Head"], ["alive", "SKEL_Spine3"], ["dead, far", "SKEL_Spine3"]]:
		var name := "edge %s" % c[0]
		var h := ped()
		await ticks(6)
		var plat := StaticBody3D.new()
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(4, 3, 4)
		cs.shape = box
		plat.add_child(cs)
		add_child(plat)
		var at := host.entity(h).global_position
		plat.global_position = at + Vector3(0, 1.5, -1.75)   # (its edge 0.25 m behind the ped's back: shot from the front)
		await ticks(2)
		host.move_entity(h, at + Vector3(0, 3.0 + NativesWorld.PED_ROOT_HEIGHT, 0))
		await ticks(12)
		check(absf(coords(h).z - ROOT_Z - 3.0) < 0.05, name + ": it stands on the platform")
		if c[0] == "dead, far":
			cam.global_position = at + Vector3(45, 2, 0)
		if (c[0] as String).begins_with("dead"):
			weak(h)
		else:
			strong(h)
		var w := watch(h)
		await ticks(4)
		fire(h, c[1], "WEAPON_PUMPSHOTGUN")
		await ticks(72 * 8)
		var hip: Vector3 = w.at("SKEL_Pelvis")
		var on_top := absf(hip.x - plat.global_position.x) < 2.1 and absf(hip.z - plat.global_position.z) < 2.1
		var ground := FLOOR_Z + (3.0 if on_top else 0.0)
		var up := hip.y - ground
		check(up < (0.45 if (c[0] as String).begins_with("dead") else 1.15) and up > -0.1, name + ": hips %.2f m over the ground under it" % up)
		check(absf(coords(h).z - 1.0 - ground) < 0.35, name + ": GET_ENTITY_COORDS too (%.2f m off)" % (coords(h).z - 1.0 - ground))
		w.queue_free()
		host.delete_entity(h)
		plat.queue_free()
		await ticks(3)

func _case_part() -> void:
	# down on its back: a round into the head as it is drawn is a head shot
	var h := ped()
	await ticks(8)
	strong(h)
	fire(h, "SKEL_Spine3", "WEAPON_PUMPSHOTGUN")
	var w := watch(h)
	await ticks(70)
	strong(h)
	body(simulating(h) and pelvis_h(w) < 0.5, "part: it is down, its body live (%.2f)" % pelvis_h(w))
	for c: Array in [["SKEL_Head", ["HEAD", "NECK"]], ["SKEL_Pelvis", ["BUTTOCKS", "SPINE0", "SPINE1", "THIGH_LEFT", "THIGH_RIGHT"]]]:
		var aim: Vector3 = w.at(c[0])
		var from := aim + Vector3(0.3, 4.0, 0.0)
		var res := CombatHits.shoot(player, from, (aim - from).normalized(), WeaponData.get_info("WEAPON_PISTOL"))
		body(str(res.get("part", "")) in c[1], "part: a round into its drawn %s counts as %s" % [c[0], res.get("part", res.get("kind"))])
		await ticks(1)
	w.queue_free()

func _case_again() -> void:
	for mode: String in ["getting up", "blending back", "moved by the script", "revived", "dead", "done"]:
		var h := ped()
		await ticks(8)
		strong(h)
		if mode in ["revived", "dead"]:
			weak(h)
		var w := watch(h)
		fire(h, "SKEL_Head" if mode in ["revived", "dead"] else "SKEL_Spine3", "WEAPON_CARBINERIFLE" if mode == "getting up" else "WEAPON_PISTOL")
		await ticks(20)
		match mode:
			"getting up", "blending back":
				var n := 0
				while n < 72 * 8 and not (rag(h) != null and rag(h).sim == null and rag(h).mode == PedRagdoll.Mode.GETUP) and not old:
					await get_tree().process_frame
					n += 1
				await ticks(12)
				var c0 := coords(h)
				fire(h)
				await ticks(20)
				var d := Vector2(coords(h).x - c0.x, coords(h).y - c0.y).length()
				body(d < 0.9, "again: %s: not thrown like a runner (%.2f m in 0.28 s)" % [mode, d])
				await until_back(h)
			"moved by the script":
				set_coords(h, coords(h) + Vector3(3, 0, 0))
			"revived":
				await ticks(72 * 6)
				nat("SET_ENTITY_HEALTH", [h, 200, 0, 0])
			"dead":
				await ticks(72 * 7)
			"done":
				await until_back(h)
		await ticks(40)
		body(clean(h) == "", "again: %s: a clean skeleton%s" % [mode, "" if clean(h) == "" else ": " + clean(h)])
		check(int(nat("DOES_ENTITY_EXIST", [h])) == 1 and (pelvis_h(w) > 0.7 or mode in ["revived", "dead"]), "again: %s: it is there and stands (%.2f)" % [mode, pelvis_h(w)])
		w.queue_free()
		host.delete_entity(h)
		await ticks(3)
