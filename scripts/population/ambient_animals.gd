class_name AmbientAnimals
extends Node
## Ambient animals (animals round 10-27), from the game's data (AnimalData: converter/animals.py):
##
## Where and when:
##   * the animal scenario points within SPAWN_R m (scenario/*.ymt regions and the telegraph poles' spawn points:
##     deer, boar, coyotes, mountain lions, rabbits, rats, cows, pigs, hens, cats, small dogs, crows, pigeons, gulls,
##     cormorants, chickenhawks), at their hours (iTimeStartOverride / End), their probability (the point's, else the
##     type's SpawnProbability: a pole's bird 0.2, rolled once per visit as InstanceCreationTiedToSpawnProbability says),
##     not in the rain for the types whose condition is CScenarioConditionRaining False / DontSpawnInRain, and at most
##     MaxNoInRange animals of a type within its Range of the point (one mountain lion on the island, four deer within
##     100 m ...). The point's model set, else the type's Models set, picks the model. WORLD_DOG_* points stay
##     PedPopulation's (their fitted plaza / cul-de-sac dogs); those dogs react through here too.
##   * the zone schedule's animal popgroups (popcycle.dat x popgroups.ymt flags): Birds_City / _Countryside / _Ocean
##     (aerial: birds crossing the sky) and Birds_Ground_City / _Ocean (wildlife: pigeons / gulls feeding on the
##     ground near the walk network), as their share of the slot's #Peds x density.
## Behaviour (the type's own clips: enter, base, the idle variations every NextIdleTime s, exit):
##   PLAY      the scenario's base clip at the point; UseRoamTask types roam ROAM_R m to a new spot after
##             TimeTilPedLeaves s (read as seconds: INFERRED) and play again; TTL 0 with clips (coyote / lion rest,
##             howl) rests REST_S then wanders; TTL -1 stays
##   WANDER    the types with no clips (WORLD_COYOTE_WANDER / _WALK, WORLD_MOUNTAIN_LION_WANDER): walking about the
##             point within WANDER_R m, heading changes and pauses (CTaskWander's timing is code: INFERRED)
##   events    the model's decision maker (events.meta via peds.ymt DecisionMakerName: WildAnimal, Cougar, Rabbit,
##             GULL, DomesticAnimal, HEN, RAT, Cat, SmallAnimal, DOG) picks the response to EVENT_ENCROACHING_PED (the
##             player within ENCROACH_M), EVENT_FOOT_STEP_HEARD (the player running within HEAR_M),
##             EVENT_ACQUAINTANCE_PED_HATE (a hated player within SEE_M: relationships.dat), EVENT_SHOT_FIRED /
##             _WHIZZED_BY / _BULLET_IMPACT, EVENT_EXPLOSION and EVENT_DAMAGE (PedReactions forwards them):
##               RESPONSE_TASK_FLEE / _SCENARIO_FLEE / _EXHAUSTED_FLEE / _GROWL_AND_FLEE   FLEE (gallop away)
##               RESPONSE_TASK_FLY_AWAY      FLY (takeoff, flapping climb, away)
##               RESPONSE_TASK_WALK_AWAY     WALK_AWAY
##               RESPONSE_TASK_COMBAT / _THREAT   ATTACK unless the combat info says BF_AlwaysFlee (deer, coyotes,
##                                           boar ... flee; the mountain lion attacks: the Cougar decision maker's
##                                           COMBAT_RESPONSE_ENCROACHMENT); a dog without hate rolls its bravery
##   ATTACK    gallop to the player, the model's attack (results.meta AR_<x>_attack clip) within WeaponRange (1.6 m,
##             every animal weapon in weapons.meta) and its damage (damages.meta DAR_*: cougar 50, coyote 20, dogs 50)
##             at the clip's contact (CONTACT_AT of its length: INFERRED)
##   death     CombatDeath / PedImpacts hand animal deaths here: the move set's dying clip (birds fall first), held on
##             its last frame; the carcass stays CORPSE_S s or until far and unseen (the hunting photo needs it)
## Budget: at most MAX_LAND + MAX_GROUND_BIRDS + MAX_FLYING animals (OURS: the Quest's ped LOD / anim budget); they are
## ordinary AmbientPeds in PedPopulation.peds, so the ped LODs, ANIM_HZ and FAR_UPDATES_PER_FRAME apply to them.

const ANIMAL := 110   ## AmbientPed.state while driven here (PedPopulation leaves it alone)

# budgets (OURS: the Quest's frame; the game's own caps are the types' MaxNoInRange, applied too)
const MAX_LAND := 6
## OURS (vehicles and wildlife round 10-31): one scenario type takes at most this many of the MAX_LAND slots. With every
## story region's points (32.6k, 18.9k of them WORLD_RABBIT_EATING, MaxNoInRange 15) the rabbits would fill the six
## land slots on most country roads, and the deer, coyotes, boar and mountain lions at their points beside them never
## got one. The game has no such slot budget (its own MaxNoInRange per type applies, as here).
const MAX_SAME_TYPE := 3
const MAX_GROUND_BIRDS := 6
const MAX_FLYING := 3
# spawn / despawn ranges (INFERRED: the game's scenario spawn ranges are code)
const SPAWN_R := 110.0
const POP_IN_VIEW_M := 60.0      ## a point in view nearer than this does not spawn (animals appear out of sight)
const DESPAWN_M := 150.0
const DESPAWN_UNSEEN_M := 120.0
const HISTORY_S := 60.0          ## a point used lately waits this long (SpawnHistoryRange's time: INFERRED)
const CHECK_DT := 0.5
# behaviour (INFERRED: CTaskRoam / CTaskWander / CTaskSmartFlee timings are code)
const ROAM_R := 12.0
const WANDER_R := 60.0
const REST_S := 30.0
const ENCROACH_M := 12.0
const ENCROACH_BIRD_M := 6.0
const HEAR_M := 25.0
const HEAR_RUN_MS := 2.5         ## the player moving faster than this on foot is heard (sprint / run)
const VEHICLE_NEAR_M := 20.0
const SEE_M := 30.0
const SHOT_HEAR_M := 80.0
const WHIZZ_M := 3.0
const IMPACT_M := 6.0
const EXPLOSION_HEAR_M := 100.0
const FLEE_SAFE_M := 80.0
const FLEE_MAX_S := 20.0
const EXHAUSTED_S := 6.0         ## RESPONSE_TASK_EXHAUSTED_FLEE (cows, pigs): a short gallop, then a walk
const WALK_AWAY_S := 6.0
const ATTACK_RANGE := 1.6        ## weapons.meta WeaponRange of every animal weapon (WEAPON_COUGAR, _COYOTE ...)
const CONTACT_AT := 0.45
const ATTACK_GIVEUP_M := 60.0
const TURN_RATE := 4.0
const FLY_SPEED := 9.0
const FLY_CLIMB := 3.0
const FLY_ALT := Vector2(18.0, 35.0)
const FLY_AMBIENT_ALT := Vector2(25.0, 60.0)
const FLY_SPAWN_R := Vector2(70.0, 110.0)
const GRAVITY := 9.8
const CORPSE_S := 300.0
const MAX_CORPSES := 4
## Headset bugs 11-10 (4): the user killed a mountain lion and one kept coming back at the same spot. die() released the
## point as an ordinary despawn (_released_at = now): after HISTORY_S the same point spawned again, its visit roll still
## "yes", the type's MaxNoInRange counted only the living (WORLD_MOUNTAIN_LION_*: 1 on the island), and a point 60-110 m
## away could spawn in plain view. Now, as the game's scenario spawn history and population rules read:
##   * a kill is kept in the spawn history: no animal of that type spawns within its type's SpawnHistoryRange
##     (scenarios.meta, 50 m for every animal type; KILL_HISTORY_MIN_M at least) of the kill until KILL_HISTORY_S have
##     passed and the player has left (beyond SPAWN_R of it). The time and the leaving are INFERRED (the history's
##     lifetime is code); the range is the game's.
##   * a body counts towards its type's MaxNoInRange while it lies there (it is still a ped until cleaned up: INFERRED).
##   * no land animal spawns at a point in view, at any range (POP_IN_VIEW_M applied only near before; the ambient
##     population spawns out of sight: INFERRED from play, as PedPopulation's own rule).
##   * a body is cleaned up only out of view: after CORPSE_S, or far (DESPAWN_M) and unseen (as before, never popping
##     out in front of the player; INFERRED).
## QC_OLD_ANIMAL_RESPAWN=1: as before.
const KILL_HISTORY_S := 300.0
const KILL_HISTORY_MIN_M := 50.0
static var OLD_RESPAWN := OS.get_environment("QC_OLD_ANIMAL_RESPAWN") == "1"
var kills: Array = []   ## [type name, Godot position, msec] of the animals killed (the spawn history's kills)

enum Mode { PLAY, ROAM, WANDER, FLEE, ATTACK, FLY, FLY_AMBIENT, WALK_AWAY, KNOCKED, DYING, DEAD }

class Brain:
	extends RefCounted
	var p: AmbientPed
	var model := ""
	var info: Dictionary = {}
	var type_name := ""
	var tinfo: Dictionary = {}
	var row := -1
	var home := Vector3.ZERO
	var mode := Mode.PLAY
	var t := 0.0
	var phase := ""
	var target := Vector3.ZERO
	var dir := Vector3.FORWARD
	var source := Vector3.ZERO
	var idle_t := 0.0
	var leave_t := -1.0
	var hit_done := false
	var vel := Vector3.ZERO
	var alt := 0.0
	var flee_task := ""
	var perceive_t := 0.0
	var corpse_t := 0.0
	var group := ""
	var bird := false

static var instance: AmbientAnimals
## the optional World menu's Animals row (scripts/world_menu/world_menu.gd; true = the game's own, the default): off
## releases every animal and spawns none (the schedules' dogs included: PedPopulation)
static var enabled := true

var pop: PedPopulation
var rng := RandomNumberGenerator.new()
var brains := {}          ## AmbientPed -> Brain
var corpses: Array = []   ## Brains of dead animals (no longer in pop.peds)
var raining := false
var stats := {"spawned": 0, "fled": 0, "flew": 0, "attacks": 0, "hits_on_player": 0, "killed": 0, "events": 0}
var _check_t := 0.0
var _used := {}           ## point row -> Brain
var _released_at := {}    ## point row -> msec
var _rolled := {}         ## point row -> bool (the visit's probability roll)
var _cand := PackedInt32Array()
var _cand_at := Vector3.INF
var _health: Node = null

func _init() -> void:
	rng.seed = 11
	instance = self

func _exit_tree() -> void:
	if instance == self:
		instance = null

static func of_ped(p: Node) -> bool:
	return p is AmbientPed and AnimalData.is_animal((p as AmbientPed).model)

# -- per frame ------------------------------------------------------------------------------------------------------

func update(dt: float, cam: Vector3) -> void:
	if not enabled:
		_release_all()
		return
	if pop == null or not AnimalData.points_ready():
		return
	var t0 := Time.get_ticks_usec()
	_prune()
	_check_t -= dt
	if _check_t <= 0.0:
		_check_t = CHECK_DT
		_spawn(cam)
		_despawn(cam)
	for p in brains.keys():
		var b: Brain = brains[p]
		_think(b, dt, cam)
	for i in range(corpses.size() - 1, -1, -1):
		var c: Brain = corpses[i]
		if not is_instance_valid(c.p):
			corpses.remove_at(i)
			continue
		_corpse_step(c, dt, cam)
	FrameProbe.add("peds.animals", Time.get_ticks_usec() - t0)

func _prune() -> void:
	for p in brains.keys():
		var b: Brain = brains[p]
		if not is_instance_valid(p) or (p as AmbientPed).gone or not pop.peds.has(p):
			if is_instance_valid(p) and (p as AmbientPed).get_meta("qc_dead", false):
				continue   # (a death in flight: die() moved it to the corpses)
			_forget(b)
			brains.erase(p)

func _forget(b: Brain) -> void:
	if b.row >= 0:
		_used.erase(b.row)
		_released_at[b.row] = Time.get_ticks_msec()

func counts() -> Dictionary:
	var c := {"land": 0, "ground_birds": 0, "flying": 0, "corpses": corpses.size()}
	for p in brains:
		var b: Brain = brains[p]
		c[_slot(b)] += 1
	return c

func _slot(b: Brain) -> String:
	if b.mode == Mode.FLY_AMBIENT:
		return "flying"
	return "ground_birds" if b.bird else "land"

# -- spawning -------------------------------------------------------------------------------------------------------

func _cam_seen(pos: Vector3) -> bool:
	return pop._in_view_margin(pos)

func _spawn(cam: Vector3) -> void:
	var c := counts()
	if _cand_at.distance_to(cam) > 10.0:
		_cand = AnimalData.near(cam, SPAWN_R)
		_cand_at = cam
		# the visit's rolls of points that left the range are forgotten
		var keep := {}
		for k in _cand:
			if _rolled.has(k):
				keep[k] = _rolled[k]
		_rolled = keep
	if not _cand.is_empty():
		var start := rng.randi() % _cand.size()
		for n in _cand.size():
			var k := _cand[(start + n) % _cand.size()]
			if _try_point(k, cam, c):
				break   # one new animal per check (an instance a frame at most: PedPopulation._acquire)
	var sl: Dictionary = pop.data.slot(pop.hour) if pop.data != null else {}
	if not sl.is_empty():
		_spawn_group_birds(cam, sl, c)

func _try_point(k: int, cam: Vector3, c: Dictionary) -> bool:
	if _used.has(k):
		return false
	var row: Array = AnimalData.points()[k]
	var tn := AnimalData.type_name(row)
	if tn.begins_with("WORLD_DOG_"):
		return false   # PedPopulation's dogs
	var ti := AnimalData.type_info(tn)
	if ti.is_empty():
		return false
	var now := Time.get_ticks_msec()
	if now - int(_released_at.get(k, -1000000)) < HISTORY_S * 1000.0:
		return false
	if not AnimalData.hours_ok(row, pop.hour):
		return false
	if raining and (("CScenarioConditionRaining=false" in ti.get("conditions", [])) or "DontSpawnInRain" in ti.get("flags", [])):
		return false
	var pos := AnimalData.row_pos(row)
	var d := pos.distance_to(cam)
	if (d < POP_IN_VIEW_M or not OLD_RESPAWN) and _cam_seen(pos):
		return false
	if not OLD_RESPAWN and kill_blocks(tn, pos, float(ti.get("history_range", 0.0)), cam, now,
			AnimalData.models_of_set(AnimalData.set_of(row))):
		return false
	# the probability: the point's own (percent) when set, else the type's; rolled once per visit
	if not _rolled.has(k):
		var pp := int(row[AnimalData.R_PROB])
		var chance := float(pp) / 100.0 if pp > 0 and pp <= 100 else float(ti.get("probability", 1.0))
		_rolled[k] = rng.randf() < chance
	if not bool(_rolled[k]):
		return false
	# MaxNoInRange within Range of the point
	var mx := int(ti.get("max_in_range", 0))
	if mx > 0:
		var rr := float(ti.get("range", 0.0))
		var n := 0
		for p in brains:
			var b: Brain = brains[p]
			if b.type_name == tn and (rr <= 0.0 or (p as Node3D).global_position.distance_to(pos) <= rr):
				n += 1
		if not OLD_RESPAWN:
			var set_models := AnimalData.models_of_set(AnimalData.set_of(row))
			for cb in corpses:
				var cbb := cb as Brain
				var same_kind := cbb.type_name == tn or (cbb.type_name == "" and cbb.model in set_models)
				if same_kind and is_instance_valid(cbb.p) and (rr <= 0.0 or cbb.p.global_position.distance_to(pos) <= rr):
					n += 1
		if n >= mx:
			return false
	var models: Array = AnimalData.models_of_set(AnimalData.set_of(row)).filter(func(m): return pop.data.pop.get("peds", {}).has(m))
	if models.is_empty():
		return false
	var bird := str(AnimalData.model(str(models[0])).get("kind", "")) == "bird"
	if bird and int(c["ground_birds"]) >= MAX_GROUND_BIRDS:
		return false
	if not bird and int(c["land"]) >= MAX_LAND:
		return false
	if not bird:
		var same := 0
		for p2 in brains:
			var b2: Brain = brains[p2]
			if b2.type_name == tn and not b2.bird:
				same += 1
		if same >= MAX_SAME_TYPE:
			return false
	var b := _make(models, pos, tn, ti, row)
	if b == null:
		return false
	b.row = k
	_used[k] = b
	return true

## A kill in the spawn history keeps type `tn` (or a point whose `models` hold the killed model) from spawning at `pos`
## (see KILL_HISTORY_S); old kills are dropped.
func kill_blocks(tn: String, pos: Vector3, history_range: float, cam: Vector3, now: int, models: Array = []) -> bool:
	var r := maxf(history_range, KILL_HISTORY_MIN_M)
	var blocked := false
	for i in range(kills.size() - 1, -1, -1):
		var k: Array = kills[i]
		var kp: Vector3 = k[1]
		if now - int(k[2]) >= KILL_HISTORY_S * 1000.0 and kp.distance_to(cam) > SPAWN_R:
			kills.remove_at(i)   # (the time is up and the player has left)
			continue
		if kp.distance_to(pos) <= r and ((str(k[0]) != "" and str(k[0]) == tn) or (k.size() > 3 and str(k[3]) in models)):
			blocked = true
	return blocked

## A new animal of one of `models` at `pos` playing type `tn` (null while its outfit / clips still load).
func _make(models: Array, pos: Vector3, tn: String, ti: Dictionary, row: Array) -> Brain:
	var sub := []
	for m in models:
		sub.append([m, 1.0])
	var spec := pop._choose_outfit(sub)
	if spec.is_empty():
		return null
	var m: String = spec[0]
	var info := AnimalData.model(m)
	if info.is_empty() or not _libs_ready(info, ti):
		return null
	var p := pop._acquire(spec)
	if p == null:
		return null
	var b := Brain.new()
	b.p = p
	b.model = m
	b.info = info
	b.type_name = tn
	b.tinfo = ti
	b.home = pos
	b.bird = str(info.get("kind", "")) == "bird"
	p.state = ANIMAL
	p.scenario_index = -1
	p.node_cur = -1
	p.node_next = -1
	p.global_position = pos
	var heading := float(row[AnimalData.R_HEADING]) if not row.is_empty() else 0.0
	if "IgnoreScenarioPointHeading" in ti.get("flags", []) or "RandomizeSpawnedPedHeading" in ti.get("flags", []) or row.is_empty():
		heading = rng.randf() * TAU
	p.rotation = Vector3(0.0, heading, 0.0)
	p.set_meta("qc_body", info.get("body", {}))
	p.set_meta("qc_health", CombatHits.PED_HEALTH)
	pop.peds.append(p)
	brains[p] = b
	stats["spawned"] += 1
	# the types with no clips (WORLD_COYOTE_WANDER / _WALK, WORLD_MOUNTAIN_LION_WANDER) are wander points; a bird
	# without clips (a telegraph pole's) stands in its move set's idle
	if tn != "" and not b.bird and (ti.get("base", []) as Array).is_empty():
		_start_wander(b)
	else:
		_start_play(b, true)
	return b

## Every clip dictionary the animal may play, loaded (threaded) first: its movement set, the type's clips, the attack
## and the get-up.
func _libs_ready(info: Dictionary, ti: Dictionary) -> bool:
	var ok := pop._lib_ready(str(info.get("move", "")))
	for key in ["base", "enter", "exit", "idles"]:
		for e in ti.get(key, []):
			ok = pop._lib_ready(str((e as Dictionary).get("dict", ""))) and ok
	var att: Dictionary = info.get("attack", {})
	if not att.is_empty():
		ok = pop._lib_ready(str(att.get("dict", ""))) and ok
	if str(info.get("getup", "")) != "":
		ok = pop._lib_ready(str(info["getup"])) and ok
	return ok

## The schedule's animal groups: aerial (birds crossing the sky) and wildlife (birds on the ground by the walk
## network), each as its share of the slot's #Peds x density (the groups' percentages over the slot's total).
func _spawn_group_birds(cam: Vector3, sl: Dictionary, c: Dictionary) -> void:
	var groups := AnimalData.groups()
	var total := 0.0
	var aerial: Array = []
	var ground: Array = []
	for g in sl.get("peds", []):
		var w := float(g[1])
		total += w
		var gi: Dictionary = groups.get(str(g[0]), {})
		if gi.is_empty():
			continue
		var f := int(gi.get("flags", 0))
		if f & AnimalData.flag("aquatic"):
			continue
		if f & AnimalData.flag("aerial"):
			aerial.append([gi, w])
		elif f & AnimalData.flag("wildlife"):
			ground.append([gi, w])
	if total <= 0.0:
		return
	var peds := float(sl.get("max_peds", 0)) * pop.density
	var want_air := mini(int(round(peds * _sum_w(aerial) / total)), MAX_FLYING)
	var want_ground := mini(int(round(peds * _sum_w(ground) / total)), MAX_GROUND_BIRDS)
	if int(c["flying"]) < want_air and not aerial.is_empty():
		_spawn_flyer(cam, _pick_group(aerial))
	if int(c["ground_birds"]) < want_ground and not ground.is_empty():
		_spawn_ground_flock(cam, _pick_group(ground), want_ground - int(c["ground_birds"]))

static func _sum_w(a: Array) -> float:
	var s := 0.0
	for e in a:
		s += float(e[1])
	return s

func _pick_group(a: Array) -> Dictionary:
	var r := rng.randf() * _sum_w(a)
	for e in a:
		r -= float(e[1])
		if r <= 0.0:
			return e[0]
	return a.back()[0]

func _exported(models: Array) -> Array:
	return models.filter(func(m): return pop.data.pop.get("peds", {}).has(m))

func _spawn_flyer(cam: Vector3, gi: Dictionary) -> void:
	var models := _exported(gi.get("models", []))
	if models.is_empty():
		return
	var ang := rng.randf() * TAU
	var d := rng.randf_range(FLY_SPAWN_R.x, FLY_SPAWN_R.y)
	var pos := cam + Vector3(sin(ang), 0.0, cos(ang)) * d
	pos.y = cam.y + rng.randf_range(FLY_AMBIENT_ALT.x, FLY_AMBIENT_ALT.y)
	if _cam_seen(pos):
		return
	var b := _make(models, pos, "", {}, [])
	if b == null:
		return
	# across the view: towards a point on the far side of the camera
	var to := cam + Vector3(rng.randf_range(-40.0, 40.0), 0.0, rng.randf_range(-40.0, 40.0)) - pos
	to.y = 0.0
	b.dir = to.normalized()
	b.alt = pos.y
	b.mode = Mode.FLY_AMBIENT
	b.t = 0.0
	b.p.rotation.y = atan2(-b.dir.x, -b.dir.z)
	_play_move(b, "flapping", 0.0)

## A small flock (1-3) of a ground bird group's model feeding beside a walk node out of view.
func _spawn_ground_flock(cam: Vector3, gi: Dictionary, room: int) -> void:
	var models := _exported(gi.get("models", []))
	if models.is_empty() or pop.data == null:
		return
	var tn := _ground_type_for(str(models[0]))
	var ti := AnimalData.type_info(tn)
	var near := pop.data.walk_near(cam, 50.0)
	if near.is_empty():
		return
	for _try in 6:
		var i := near[rng.randi() % near.size()]
		var at := pop.data.walk_pos[i]
		var d := at.distance_to(cam)
		if d < 15.0 or (d < POP_IN_VIEW_M and _cam_seen(at)):
			continue
		var n := mini(rng.randi_range(1, 3), room)
		for k in n:
			var off := Vector3(rng.randf_range(-1.5, 1.5), 0.0, rng.randf_range(-1.5, 1.5))
			var b := _make(models, at + off, tn, ti, [])
			if b == null:
				return
			b.group = "ground"
		return

## The feeding (else standing) scenario type of a bird model, for its clips.
func _ground_type_for(m: String) -> String:
	var best := ""
	for tn in (AnimalData.meta().get("types", {}) as Dictionary):
		var ti := AnimalData.type_info(str(tn))
		if (ti.get("base", []) as Array).is_empty():
			continue
		if m in AnimalData.models_of_set(str(ti.get("models", ""))):
			if str(tn).contains("FEEDING"):
				return str(tn)
			best = str(tn)
	return best

func _despawn(cam: Vector3) -> void:
	for p in brains.keys():
		var b: Brain = brains[p]
		if b.mode == Mode.ATTACK:
			continue
		var d := (p as Node3D).global_position.distance_to(cam)
		if d > DESPAWN_M or (d > DESPAWN_UNSEEN_M and not pop._in_view((p as Node3D).global_position)):
			_release(b)

## The World menu's Animals Off: every animal, the schedules' dogs among the ambient peds too, goes (PedPopulation's
## despawn pass releases them to its pool).
func _release_all() -> void:
	for p in brains.keys():
		_release(brains[p])
	if pop != null:
		for p in pop.peds:
			if of_ped(p) and not (p as AmbientPed).gone:
				(p as AmbientPed).gone = true

func _release(b: Brain) -> void:
	_forget(b)
	brains.erase(b.p)
	if is_instance_valid(b.p):
		if b.p.has_meta("qc_body"):
			b.p.remove_meta("qc_body")
		b.p.gone = true   # (PedPopulation's despawn pass releases it to its pool)
		b.p.state = AmbientPed.WANDER
		b.p.player.speed_scale = 1.0

# -- clips ----------------------------------------------------------------------------------------------------------

func _play_move(b: Brain, clip: String, blend := 0.25, from_start := false) -> bool:
	var mv := str(b.info.get("move", ""))
	var c := _gait(b, clip)
	if mv == "" or c == "":
		return false
	b.p.play("am", mv, c, blend, from_start)
	return true

## A clip of the movement set, the nearest one there for a gait that set lacks (gallop -> canter -> trot -> run ...).
func _gait(b: Brain, clip: String) -> String:
	var have: Array = b.info.get("clips", [])
	var chain := {"gallop": ["gallop", "canter", "run", "trot", "walk"], "canter": ["canter", "trot", "run", "gallop", "walk"],
		"trot": ["trot", "canter", "run", "walk"], "run": ["run", "canter", "gallop", "trot", "walk"],
		"glide": ["glide", "flapping"], "takeoff": ["takeoff", "flapping"], "dying": ["dying", "dead_left", "dead_down"]}
	for c in chain.get(clip, [clip]):
		if c in have:
			return c
	return ""

func _gait_speed(b: Brain, clip: String) -> float:
	var c := _gait(b, clip)
	return b.p.speed_of("%s/%s" % [str(b.info.get("move", "")), c]) if c != "" else 0.0

func _play_entry(b: Brain, key: String, blend := 0.25, from_start := true) -> bool:
	var es: Array = b.tinfo.get(key, [])
	if es.is_empty():
		return false
	var e: Dictionary = es[rng.randi() % es.size()]
	var clips: Array = e.get("clips", [])
	if clips.is_empty():
		return false
	var dname := str(e["dict"])
	var cn := str(clips[rng.randi() % clips.size()])
	if key == "base" and "base" in clips:
		cn = "base"
	b.p.play("ax_" + dname.md5_text().left(8), dname, cn, blend, from_start)
	return true

func _clip_done(b: Brain, tail := 0.05) -> bool:
	return not b.p.player.is_playing() or b.p.player.current_animation_position >= b.p.clip_length() - tail

# -- behaviour ------------------------------------------------------------------------------------------------------

func _start_play(b: Brain, first: bool) -> void:
	b.mode = Mode.PLAY
	b.t = 0.0
	b.idle_t = float(b.tinfo.get("next_idle", 0.0))
	var ttl := float(b.tinfo.get("ttl", -1.0))
	var roam: bool = "UseRoamTask" in b.tinfo.get("flags", [])
	b.leave_t = ttl if ttl > 0.0 and roam else (REST_S if ttl == 0.0 else -1.0)
	if ttl > 0.0 and roam:
		b.leave_t = maxf(ttl, 4.0) + rng.randf_range(0.0, 6.0)
	if first and _play_entry(b, "enter", 0.0):
		b.phase = "enter"
	elif _play_entry(b, "base", 0.0 if first else 0.3, false):
		b.phase = "base"
		if first:
			b.p.player.seek(rng.randf() * maxf(b.p.clip_length(), 0.1), true)
	else:
		b.phase = "idle"
		_play_move(b, "idle", 0.0 if first else 0.3)
		if first:
			b.p.player.seek(rng.randf() * maxf(b.p.clip_length(), 0.1), true)

func _start_wander(b: Brain) -> void:
	b.mode = Mode.WANDER
	b.t = 0.0
	b.phase = "walk"
	b.leave_t = rng.randf_range(6.0, 14.0)
	b.dir = Vector3(sin(b.p.rotation.y), 0.0, cos(b.p.rotation.y)) * -1.0
	_play_move(b, "walk", 0.3)

func _think(b: Brain, dt: float, cam: Vector3) -> void:
	if not brains.has(b.p):
		return   # (released earlier in this frame's pass)
	b.t += dt
	if b.mode in [Mode.PLAY, Mode.ROAM, Mode.WANDER, Mode.WALK_AWAY]:
		b.perceive_t -= dt
		if b.perceive_t <= 0.0:
			b.perceive_t = 0.25
			_perceive(b)
			if not brains.has(b.p):
				return
	match b.mode:
		Mode.PLAY:
			_play_step(b, dt)
		Mode.ROAM:
			if _walk_to(b, b.target, "walk", dt, 1.0):
				_start_play(b, false)
		Mode.WANDER:
			_wander_step(b, dt)
		Mode.WALK_AWAY:
			_move(b, b.dir, _gait_speed(b, "walk"), dt)
			if b.t > WALK_AWAY_S:
				_start_wander(b)
		Mode.FLEE:
			_flee_step(b, dt)
		Mode.ATTACK:
			_attack_step(b, dt)
		Mode.FLY, Mode.FLY_AMBIENT:
			_fly_step(b, dt, cam)
		Mode.KNOCKED:
			if _clip_done(b):
				_react_task(b, "RESPONSE_TASK_FLEE", b.source)

func _play_step(b: Brain, dt: float) -> void:
	match b.phase:
		"enter":
			if _clip_done(b):
				_play_entry(b, "base", 0.2, false)
				b.phase = "base"
		"idle_var":
			if _clip_done(b):
				_play_entry(b, "base", 0.3, false)
				b.phase = "base"
		"exit":
			if _clip_done(b):
				_leave_play(b)
				return
		_:
			if b.idle_t > 0.0 and not (b.tinfo.get("idles", []) as Array).is_empty():
				b.idle_t -= dt
				if b.idle_t <= 0.0:
					b.idle_t = float(b.tinfo.get("next_idle", 0.0)) * rng.randf_range(0.8, 1.6)
					if _play_entry(b, "idles", 0.3):
						b.phase = "idle_var"
						return
	if b.leave_t > 0.0 and b.phase in ["base", "idle"]:
		b.leave_t -= dt
		if b.leave_t <= 0.0:
			# DontTimeoutUntilIdleFinishes: the base / idle in progress plays out first (the exit clip then)
			if _play_entry(b, "exit", 0.25):
				b.phase = "exit"
			else:
				_leave_play(b)

func _leave_play(b: Brain) -> void:
	if "UseRoamTask" in b.tinfo.get("flags", []):
		b.mode = Mode.ROAM
		b.t = 0.0
		var a := rng.randf() * TAU
		b.target = b.home + Vector3(sin(a), 0.0, cos(a)) * rng.randf_range(ROAM_R * 0.3, ROAM_R)
		_play_move(b, "walk", 0.3)
	else:
		_start_wander(b)

func _wander_step(b: Brain, dt: float) -> void:
	b.leave_t -= dt
	if b.phase == "pause":
		if b.leave_t <= 0.0:
			b.phase = "walk"
			b.leave_t = rng.randf_range(6.0, 14.0)
			var away := b.p.global_position - b.home
			away.y = 0.0
			var a := rng.randf_range(-1.2, 1.2)
			b.dir = b.dir.rotated(Vector3.UP, a)
			if away.length() > WANDER_R * 0.7:
				b.dir = (-away).normalized().rotated(Vector3.UP, rng.randf_range(-0.5, 0.5))
			_play_move(b, "trot" if rng.randf() < 0.25 else "walk", 0.3)
		return
	var gait := _gait(b, b.p.clip.get_slice("/", 1)) if b.p.clip.begins_with("am/") else "walk"
	_move(b, b.dir, _gait_speed(b, gait if gait != "" else "walk"), dt)
	if b.leave_t <= 0.0:
		b.phase = "pause"
		b.leave_t = rng.randf_range(2.0, 6.0)
		_play_move(b, "idle", 0.4)

## Walks towards `to`; true on arrival (within `r` m).
func _walk_to(b: Brain, to: Vector3, gait: String, dt: float, r: float) -> bool:
	var d := to - b.p.global_position
	d.y = 0.0
	if d.length() <= r or b.t > 30.0:
		return true
	_move(b, d.normalized(), _gait_speed(b, gait), dt)
	return false

## Turns towards `dir` and moves `speed` m/s along the facing, on the collision floor (PedPopulation's floor rays).
func _move(b: Brain, dir: Vector3, speed: float, dt: float) -> void:
	var p := b.p
	if dir.length_squared() > 1e-6:
		p.rotation.y = lerp_angle(p.rotation.y, atan2(-dir.x, -dir.z), clampf(dt * TURN_RATE, 0.0, 1.0))
	p.global_position += -p.global_basis.z * maxf(speed, 0.3) * dt
	pop._ground_off_network(p, NAN)

# -- events and responses -------------------------------------------------------------------------------------------

func _player_pos() -> Vector3:
	return pop.player_node.global_position if pop.player_node != null else pop._camera_pos()

func _perceive(b: Brain) -> void:
	var pp := _player_pos()
	var d := b.p.global_position.distance_to(pp)
	var v := Vector3(pop._player_vel.x, 0.0, pop._player_vel.z).length()
	if pop.player_on_foot:
		if d < (ENCROACH_BIRD_M if b.bird else ENCROACH_M):
			if event(b, "EVENT_ENCROACHING_PED", pp):
				return
		if d < HEAR_M and v > HEAR_RUN_MS:
			if event(b, "EVENT_FOOT_STEP_HEARD", pp):
				return
	elif d < VEHICLE_NEAR_M and v > 4.0:
		if event(b, "EVENT_ENCROACHING_PED", pp):
			return
	if d < SEE_M and PedReactions.relation(str(b.info.get("rel_group", "")), "PLAYER") == "Hate":
		event(b, "EVENT_ACQUAINTANCE_PED_HATE", pp)

## The animal's decision maker's response to an event from the player (`by` null) or another entity; true when it
## acted. The first decision valid on foot whose chance wins applies (the source's column: Chance_SourcePlayer for the
## player, _SourceOther otherwise).
func event(b: Brain, ev: String, source: Vector3, by: Node3D = null) -> bool:
	stats["events"] += 1
	var dm := str(b.info.get("decision_maker", "DEFAULT"))
	var dist_sq := b.p.global_position.distance_squared_to(source)
	for d in AnimalData.decisions(dm, ev):
		var f: Array = d.get("flags", [])
		if not "ValidOnFoot" in f:
			continue
		var mn := float(d.get("distance_min_sq", -1.0))
		var mx := float(d.get("distance_max_sq", -1.0))
		if (mn >= 0.0 and dist_sq < mn) or (mx >= 0.0 and dist_sq > mx):
			continue
		var ch := float(d.get("chance_player" if by == null else "chance_other", 0.0))
		if ch <= 0.0 or rng.randf() >= ch:
			continue
		return _react_task(b, str(d.get("task", "")), source)
	return false

func _always_flee(b: Brain) -> bool:
	return "BF_AlwaysFlee" in b.info.get("behaviour_flags", [])

const FLEE_TASKS := ["RESPONSE_TASK_FLEE", "RESPONSE_TASK_SCENARIO_FLEE", "RESPONSE_TASK_EXHAUSTED_FLEE",
	"RESPONSE_TASK_GROWL_AND_FLEE", "RESPONSE_TASK_SHOCKING_EVENT_HURRY_AWAY", "RESPONSE_TASK_FLY_AWAY"]

func _react_task(b: Brain, task: String, source: Vector3) -> bool:
	if task in FLEE_TASKS:
		if b.bird:
			if b.mode != Mode.FLY:
				_start_fly(b, source)
		else:
			_start_flee(b, source, task)
		return true
	if task == "RESPONSE_TASK_WALK_AWAY":
		var away := b.p.global_position - source
		away.y = 0.0
		b.mode = Mode.WALK_AWAY
		b.t = 0.0
		b.dir = away.normalized() if away.length() > 0.01 else -b.p.global_basis.z
		_play_move(b, "walk", 0.3)
		return true
	if task == "RESPONSE_TASK_COMBAT" or task == "RESPONSE_TASK_THREAT":
		if b.bird:
			if b.mode != Mode.FLY:
				_start_fly(b, source)
			return true
		if _always_flee(b) or (b.info.get("attack", {}) as Dictionary).is_empty() \
				or (PedReactions.relation(str(b.info.get("rel_group", "")), "PLAYER") != "Hate" and not _brave(b)):
			_start_flee(b, source, "RESPONSE_TASK_FLEE")
			return true
		if b.mode != Mode.ATTACK:
			_start_attack(b)
		return true
	return false

## A dog that does not hate the player rolls its bravery's threat response (pedpersonality: the fight weight against
## an armed threat; INFERRED: the player counts as armed).
func _brave(b: Brain) -> bool:
	if not PedCombat.exists():
		return false
	var bt: Dictionary = (PedCombat.doc().get("bravery", {}) as Dictionary).get(str(b.info.get("bravery", "")), {})
	var w: Dictionary = (bt.get("threat", {}) as Dictionary).get("armed", {})
	var fight := float(w.get("fight", 0.0))
	var flee := float(w.get("flee", 0.0))
	return fight + flee > 0.0 and rng.randf() * (fight + flee) < fight

func _leave_point(b: Brain) -> void:
	if b.row >= 0:
		_used.erase(b.row)
		_released_at[b.row] = Time.get_ticks_msec()
		b.row = -1

func _start_flee(b: Brain, source: Vector3, task: String) -> void:
	_leave_point(b)
	stats["fled"] += 1
	b.mode = Mode.FLEE
	b.t = 0.0
	b.source = source
	b.flee_task = task
	var away := b.p.global_position - source
	away.y = 0.0
	b.dir = (away.normalized() if away.length() > 0.01 else -b.p.global_basis.z).rotated(Vector3.UP, rng.randf_range(-0.4, 0.4))
	_play_move(b, "gallop", 0.15)

func _flee_step(b: Brain, dt: float) -> void:
	var exhausted := b.flee_task == "RESPONSE_TASK_EXHAUSTED_FLEE" and b.t > EXHAUSTED_S
	var gait := "walk" if exhausted else "gallop"
	if exhausted and b.phase != "tired":
		b.phase = "tired"
		_play_move(b, "walk", 0.4)
	var away := b.p.global_position - b.source
	away.y = 0.0
	if away.length() > 0.01:
		b.dir = b.dir.lerp(away.normalized(), clampf(dt * 0.5, 0.0, 1.0)).normalized()
	_move(b, b.dir, _gait_speed(b, gait), dt)
	var far := b.p.global_position.distance_to(b.source) > FLEE_SAFE_M or b.t > FLEE_MAX_S
	# RESPONSE_TASK_SCENARIO_FLEE (the rabbits): to the type's flee point and gone (WORLD_RABBIT_FLEE: DespawnOnUse);
	# the flee points are not exported: gone once 20 m away and unseen (INFERRED)
	if b.flee_task == "RESPONSE_TASK_SCENARIO_FLEE" and b.t > 2.0 and not pop._in_view(b.p.global_position):
		_release(b)
		return
	if far:
		if not pop._in_view(b.p.global_position):
			_release(b)
		else:
			b.home = b.p.global_position
			_start_wander(b)

func _start_attack(b: Brain) -> void:
	_leave_point(b)
	stats["attacks"] += 1
	b.mode = Mode.ATTACK
	b.t = 0.0
	b.phase = "chase"
	_play_move(b, "gallop", 0.15)

func _attack_step(b: Brain, dt: float) -> void:
	var pp := _player_pos()
	var to := pp - b.p.global_position
	to.y = 0.0
	var d := to.length()
	if d > ATTACK_GIVEUP_M or not pop.player_on_foot:
		b.home = b.p.global_position
		_start_wander(b)
		return
	var reach := ATTACK_RANGE + float((b.info.get("body", {}) as Dictionary).get("radius", 0.2))
	match b.phase:
		"chase":
			if d <= reach:
				var att: Dictionary = b.info.get("attack", {})
				b.phase = "strike"
				b.hit_done = false
				b.p.rotation.y = atan2(-to.x, -to.z)
				b.p.play("aa", str(att.get("dict", "")), str(att.get("clip", "attack")), 0.1, true)
			else:
				_move(b, to.normalized(), _gait_speed(b, "gallop" if d > 6.0 else "canter"), dt)
		"strike":
			if not b.hit_done and b.p.player.current_animation_position >= b.p.clip_length() * CONTACT_AT:
				b.hit_done = true
				if d <= reach + 0.5:
					_hit_player(b)
			if _clip_done(b):
				b.phase = "chase"
				_play_move(b, "gallop", 0.15)

func _hit_player(b: Brain) -> void:
	var dmg := float((b.info.get("attack", {}) as Dictionary).get("damage", 0.0))
	if dmg <= 0.0:
		return
	if _health == null or not is_instance_valid(_health):
		_health = get_tree().get_first_node_in_group(PlayerHealth.GROUP) if is_inside_tree() else null
	stats["hits_on_player"] += 1
	if _health != null and _health.has_method("damage"):
		_health.call("damage", dmg)

func _start_fly(b: Brain, source: Vector3) -> void:
	_leave_point(b)
	stats["flew"] += 1
	b.mode = Mode.FLY
	b.t = 0.0
	b.phase = "takeoff"
	b.source = source
	var away := b.p.global_position - source
	away.y = 0.0
	b.dir = (away.normalized() if away.length() > 0.01 else -b.p.global_basis.z).rotated(Vector3.UP, rng.randf_range(-0.6, 0.6))
	b.alt = b.p.global_position.y + rng.randf_range(FLY_ALT.x, FLY_ALT.y)
	b.vel = Vector3.ZERO
	_play_move(b, "takeoff", 0.1, true)

func _fly_step(b: Brain, dt: float, cam: Vector3) -> void:
	var p := b.p
	p.rotation.y = lerp_angle(p.rotation.y, atan2(-b.dir.x, -b.dir.z), clampf(dt * 2.0, 0.0, 1.0))
	var fwd := -p.global_basis.z
	var speed := FLY_SPEED
	var climb := 0.0
	if b.mode == Mode.FLY and b.phase == "takeoff":
		speed = maxf(_gait_speed(b, "takeoff"), 1.0)
		climb = FLY_CLIMB * 0.7
		if _clip_done(b, 0.1):
			b.phase = "climb"
			_play_move(b, "flapping", 0.2)
	elif p.global_position.y < b.alt - 1.0:
		climb = FLY_CLIMB
		if b.phase != "climb":
			b.phase = "climb"
			_play_move(b, "flapping", 0.3)
	else:
		# level: gliding and flapping in turns (INFERRED rhythm)
		if b.phase != "glide" and b.phase != "flap":
			b.phase = "glide"
			b.idle_t = rng.randf_range(2.0, 4.0)
			_play_move(b, "glide", 0.4)
		b.idle_t -= dt
		if b.idle_t <= 0.0:
			b.phase = "flap" if b.phase == "glide" else "glide"
			b.idle_t = rng.randf_range(1.0, 4.0)
			_play_move(b, "flapping" if b.phase == "flap" else "glide", 0.4)
		if b.mode == Mode.FLY_AMBIENT:
			b.dir = b.dir.rotated(Vector3.UP, sin(b.t * 0.3) * 0.15 * dt)
	p.global_position += fwd * speed * dt + Vector3.UP * climb * dt
	var d := p.global_position.distance_to(cam)
	if d > DESPAWN_M + 10.0 or (b.t > 25.0 and not pop._in_view(p.global_position)) or b.t > 60.0:
		_release(b)

# -- damage and death -----------------------------------------------------------------------------------------------

## Hit and alive (a bullet, a punch, a car): EVENT_DAMAGE from `source` (`by`: null the player).
func damaged(p: AmbientPed, source: Vector3, by: Node3D = null) -> void:
	var b: Brain = brains.get(p)
	if b == null:
		b = _adopt(p)
		if b == null:
			return
	if b.mode in [Mode.DYING, Mode.DEAD]:
		return
	if not event(b, "EVENT_DAMAGE", source, by):
		_react_task(b, "RESPONSE_TASK_FLEE", source)

## Knocked by a car and alive: the get-up (creatures@<x>@getup) then the damage response.
func knocked(p: AmbientPed, from: Vector3, by: Node3D = null) -> void:
	var b: Brain = brains.get(p)
	if b == null:
		b = _adopt(p)
		if b == null:
			return
	_leave_point(b)
	var g := str(b.info.get("getup", ""))
	if g != "" and pop._lib_ready(g):
		b.mode = Mode.KNOCKED
		b.t = 0.0
		b.source = from
		b.p.play("ag", g, "getup_r" if rng.randf() < 0.5 else "getup_l", 0.1, true)
	else:
		damaged(p, from, by)

## A PedPopulation dog (its scenario point) taken over when it is hit or hears a shot.
func _adopt(p: AmbientPed) -> Brain:
	if not is_instance_valid(p) or p.get_meta("qc_dead", false) or not AnimalData.is_animal(p.model):
		return null
	var info := AnimalData.model(p.model)
	if info.is_empty() or not pop._lib_ready(str(info.get("move", ""))):
		return null
	if p.scenario_index >= 0:
		pop._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	var b := Brain.new()
	b.p = p
	b.model = p.model
	b.info = info
	b.home = p.global_position
	b.bird = str(info.get("kind", "")) == "bird"
	p.state = ANIMAL
	p.set_meta("qc_body", info.get("body", {}))
	brains[p] = b
	return b

## The animal's death (CombatDeath.kill for animals): the move set's dying clip held on its last frame (a bird in the
## air falls first). The ped has left PedPopulation.peds; its clip is advanced here.
func die(p: AmbientPed, dir: Vector3) -> void:
	var b: Brain = brains.get(p)
	if b == null:
		b = Brain.new()
		b.p = p
		b.model = p.model
		b.info = AnimalData.model(p.model)
		b.bird = str(b.info.get("kind", "")) == "bird"
	brains.erase(p)
	_forget(b)
	b.row = -1
	stats["killed"] += 1
	# (the model too: a released or adopted animal's brain has no scenario type)
	kills.append([b.type_name, p.global_position, Time.get_ticks_msec(), str(p.model)])
	p.state = ANIMAL
	p.process_mode = Node.PROCESS_MODE_INHERIT
	p.set_collider(false)
	b.mode = Mode.DYING
	b.t = 0.0
	b.corpse_t = 0.0
	b.vel = Vector3(dir.x, 0.0, dir.z).normalized() * (1.0 if b.bird else 0.0)
	var airborne := b.bird and p.global_position.y > _floor_y(p) + 0.5
	b.phase = "fall" if airborne else "dying"
	if not _play_move(b, "dying", 0.1, true):
		if not _play_move(b, "dead_down" if b.bird else "dead_left", 0.1, true):
			b.phase = "dead"
	corpses.append(b)
	while corpses.size() > MAX_CORPSES:
		var old: Brain = corpses.pop_front()
		if is_instance_valid(old.p):
			old.p.queue_free()

func _floor_y(p: AmbientPed) -> float:
	var y := p.global_position.y
	var keep := p.global_position
	if p.snap_to_ground(y - 60.0):
		y = p.global_position.y
	p.global_position = keep
	return y

func _corpse_step(b: Brain, dt: float, cam: Vector3) -> void:
	var p := b.p
	b.t += dt
	match b.phase:
		"fall":
			b.vel.y -= GRAVITY * dt
			p.global_position += b.vel * dt
			var fy := _floor_y(p)
			if p.global_position.y <= fy:
				p.global_position.y = fy
				b.phase = "dying"
				_play_move(b, "dead_down", 0.1, true)
			p.advance(dt)
		"dying":
			p.advance(dt)
			if _clip_done(b, 0.02):
				p.player.pause()
				b.phase = "dead"
		_:
			b.corpse_t += dt
			var d := p.global_position.distance_to(cam)
			var seen := pop._in_view(p.global_position)
			if (b.corpse_t > CORPSE_S and (OLD_RESPAWN or not seen)) or (d > DESPAWN_M and not seen):
				corpses.erase(b)
				p.queue_free()

## Corpses within r m of a Godot position (the hunting photo's subjects).
func corpses_near(pos: Vector3, r: float) -> Array:
	var out: Array = []
	for b in corpses:
		if is_instance_valid((b as Brain).p) and (b as Brain).p.global_position.distance_to(pos) <= r:
			out.append((b as Brain).p)
	return out

# -- events from the combat code (PedReactions) ---------------------------------------------------------------------

## A shot from `muzzle` to `end`: whizzed by, bullet impact, shot fired (unsilenced, within SHOT_HEAR_M).
func on_shot(muzzle: Vector3, end: Vector3, silenced: bool, hit: Node3D = null, shooter: Node3D = null) -> void:
	for p in brains.keys() + _pop_dogs():
		if p == hit or p == shooter:
			continue
		var b: Brain = brains.get(p) if brains.has(p) else _adopt(p)
		# (an attacking animal is in combat: the shots around it are not its events -- INFERRED, as the game's
		# combat task outranks the event responses)
		if b == null or b.mode in [Mode.FLEE, Mode.FLY, Mode.ATTACK, Mode.DYING, Mode.DEAD]:
			continue
		var c: Vector3 = (p as Node3D).global_position + Vector3.UP * 0.5
		var seg := end - muzzle
		var t := clampf((c - muzzle).dot(seg) / maxf(seg.length_squared(), 1e-6), 0.0, 1.0)
		if c.distance_to(muzzle + seg * t) < WHIZZ_M:
			event(b, "EVENT_SHOT_FIRED_WHIZZED_BY", muzzle, shooter)
		elif c.distance_to(end) < IMPACT_M:
			event(b, "EVENT_SHOT_FIRED_BULLET_IMPACT", muzzle, shooter)
		elif not silenced and c.distance_to(muzzle) < SHOT_HEAR_M:
			event(b, "EVENT_SHOT_FIRED", muzzle, shooter)

func on_explosion(pos: Vector3) -> void:
	for p in brains.keys() + _pop_dogs():
		var b: Brain = brains.get(p) if brains.has(p) else _adopt(p)
		if b != null and b.mode not in [Mode.DYING, Mode.DEAD] and (p as Node3D).global_position.distance_to(pos) < EXPLOSION_HEAR_M:
			event(b, "EVENT_EXPLOSION", pos)

## PedPopulation's dogs at their points (not driven here until an event takes them over).
func _pop_dogs() -> Array:
	var out: Array = []
	for p in pop.peds:
		if is_instance_valid(p) and p.state == AmbientPed.SCENARIO and AnimalData.is_animal(p.model) and not brains.has(p):
			out.append(p)
	return out
