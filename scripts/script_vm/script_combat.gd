class_name ScriptCombat
extends RefCounted
## Health, damage, death and the fighting of script entities (the mission side of combat: armenian2's Vagos
## fight, its buddy Lamar, the player's death on a mission). Natives in natives/natives_combat.gd.
##
## Health follows the game's ped convention as its scripts read it (combat round 1: 200 at spawn, injured /
## dead below 100; CombatHits.PED_DEAD_BELOW): a script ped's health lives in its node's meta "qc_health",
## the field the player's bullets (CombatHits, scripts/combat) take damage from, so a shot from the player's
## gun and a script SET_ENTITY_HEALTH act on the same number. The player's health is PlayerHealth (the
## player's weapons, scripts/combat) when it exists, else the host's own record (headless runs).
##
## Fighting (the game's combat AI is code: these rules are INFERRED, documented in FORMATS "Scripts round 4"):
##   target     TASK_COMBAT_PED's target, or for TASK_COMBAT_HATED_TARGETS_AROUND_PED(_TIMED) the nearest
##              living entity within the radius whose relationship group this ped's group hates (5), the
##              player included (the player's group is PLAYER unless a script sets another)
##   moving     closes to ATTACK_M at RUN_MPS, or stays in its defensive sphere (SET_PED_SPHERE_DEFENSIVE_AREA)
##   shooting   a gun-armed ped fires at its weapon's time_between_shots x SHOT_GAP_K (with jitter); a shot hits
##              with the ped's accuracy (SET_PED_ACCURACY, default DEFAULT_ACCURACY; x VS_PLAYER_K on the player) and does the weapon's damage
##              after the fall-off (CombatHits.damage_at); the muzzle flash and the shot's sound are the weapon's
##   TASK_SHOOT_AT_COORD fires the same way at a point for its duration
## A ped killed by the player's gun (CombatHits -> CombatDeath) or by a script ped keeps its body (mission peds stay
## until the script deletes them or lets them go) and falls as a body near the camera (shot reactions for missions 12-24:
## script_shot.gd has the rules), else with the game's dam_ko@shot clip when it is exported.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const PED_HEALTH := 200.0
const DEAD_BELOW := 100.0
const PLAYER_GROUP := 0x6F0783F5          ## joaat("PLAYER"), RELGROUPHASH_PLAYER
const REL_HATE := 5
const ATTACK_M := 18.0                    ## INFERRED: a gunman's preferred distance to its target
const RUN_MPS := 3.4                      ## INFERRED: the generic run clip's pace
const SHOT_GAP_K := 3.0                   ## INFERRED: ped fire rate against the weapon's own (PedCombat.FIRE_K)
const VS_PLAYER_K := 0.35                 ## INFERRED: share of a ped's accuracy that lands on the player (cover, movement)
const DEFAULT_ACCURACY := 50              ## the game's script default (SET_PED_ACCURACY 0..100)
const UNARMED := 0xA2719263               ## joaat("weapon_unarmed")
const DEATH_DICT := "dam_ko@shot"
const NO_TARGET_MS := 2000                ## INFERRED: a hated-targets task with nobody left to fight ends

var host
var rng := RandomNumberGenerator.new()
var stats := {"shots": 0, "hits": 0, "kills": 0, "player_damage": 0.0}
static var _weapon_names := {}            ## weapon hash -> WEAPON_* name

func _init(h) -> void:
	host = h
	rng.seed = 0x51C0

## The WEAPON_* name of a hash ("" when the weapon data does not have it).
static func weapon_name(hash_: int) -> String:
	if _weapon_names.is_empty():
		for n in WeaponData.names():
			_weapon_names[YscVm.joaat(String(n).to_lower()) & 0xFFFFFFFF] = n
		_weapon_names[-1] = ""
	return _weapon_names.get(hash_ & 0xFFFFFFFF, "")

# -- health ------------------------------------------------------------------------------------------------
## The combat classes are loaded on use: their scripts need the game's autoloads, which headless --script runs lack.
static func _cls(nm: String) -> Variant:
	return load("res://scripts/combat/%s.gd" % nm)

## Damage after the weapon's fall-off: CombatHits.damage_at's rule (full to DamageFallOffRangeMin, then down to x
## DamageFallOffModifier at DamageFallOffRangeMax).
static func damage_at(info: Dictionary, dist: float) -> float:
	var d := float(info.get("damage", 0.0))
	var fo: Array = info.get("damage_falloff", [0.0, 0.0, 1.0])
	if float(fo[1]) <= float(fo[0]) or dist <= float(fo[0]):
		return d
	return d * lerpf(1.0, float(fo[2]), clampf((dist - float(fo[0])) / (float(fo[1]) - float(fo[0])), 0.0, 1.0))

func _player_health():  # PlayerHealth or null (untyped: see _cls)
	var p: Node3D = host.player
	if p == null or not p.is_inside_tree():
		return null
	var w := p.get_node_or_null("Weapons")
	return w.get("health") if w != null else null

func health(h: int) -> float:
	if h == host.player_handle():
		var ph = _player_health()
		if ph != null:
			return ph.health
		return float(host.entity_state(h).get("health", PED_HEALTH))
	var n: Node3D = host.entity(h)
	if n == null:
		return 0.0
	if host.is_ped(h):
		return float(n.get_meta("qc_health", host.entity_state(h).get("max_health", PED_HEALTH)))
	return float(host.entity_state(h).get("health", 1000.0))  # vehicles / objects: the game's 1000

func max_health(h: int) -> float:
	if h == host.player_handle() and _player_health() != null:
		return PED_HEALTH  # PlayerHealth.MAX
	return float(host.entity_state(h).get("max_health", PED_HEALTH if host.is_ped(h) else 1000.0))

func set_health(h: int, v: float) -> void:
	var st: Dictionary = host.entity_state(h)
	if h == host.player_handle():
		var ph = _player_health()
		if ph != null:
			ph.health = v
			if v >= DEAD_BELOW:
				ph.dead = false
		st["health"] = v
		if v < DEAD_BELOW:
			_died(h, 0, 0)
		return
	var n: Node3D = host.entity(h)
	if n == null:
		return
	if host.is_ped(h):
		n.set_meta("qc_health", v)
		if v < DEAD_BELOW:
			_died(h, 0, 0)
		elif n.get_meta("qc_dead", false):
			n.set_meta("qc_dead", false)  # revived (SET_ENTITY_HEALTH on a dead ped: the script's choice)
			var b := n.get_node_or_null("ShotBody")
			if b != null:
				b.call("revive")
			st.erase("death")
			host.mark_dead(h, false)
	else:
		st["health"] = v

func is_dead(h: int) -> bool:
	if h == host.player_handle():
		var ph = _player_health()
		if ph != null:
			return ph.dead or ph.health < DEAD_BELOW
		return float(host.entity_state(h).get("health", PED_HEALTH)) < DEAD_BELOW
	var n: Node3D = host.entity(h)
	if n == null:
		return true
	if host.is_ped(h):
		return n.get_meta("qc_dead", false) or health(h) < DEAD_BELOW
	return float(host.entity_state(h).get("health", 1000.0)) <= 0.0

func armour(h: int) -> float:
	var ph = _player_health() if h == host.player_handle() else null
	return ph.armour if ph != null else float(host.entity_state(h).get("armour", 0.0))

func set_armour(h: int, v: float) -> void:
	var ph = _player_health() if h == host.player_handle() else null
	if ph != null:
		ph.armour = v
	host.entity_state(h)["armour"] = v

func set_invincible(h: int, on: bool) -> void:
	host.entity_state(h)["invincible"] = on
	var n: Node3D = host.entity(h)
	if n != null:
		n.set_meta("qc_invincible", on)
	if h == host.player_handle():
		var ph = _player_health()
		if ph != null:
			ph.invincible = on

## A ped joins the shootable peds (CombatHits) with its health; called when the host creates it.
func adopt_ped(h: int) -> void:
	var n: Node3D = host.entity(h)
	if n == null or h == host.player_handle():
		return
	n.set_meta("qc_health", PED_HEALTH)
	n.set_meta("qc_script_ped", h)
	n.set_meta("qc_on_kill", _on_kill.bind(h))  # CombatDeath.kill hands script peds' deaths to us
	n.add_to_group("qc_shootable_peds")

## Damage from `source` (entity handle, 0 unknown) with a weapon (hash): health, armour, the damage record.
func damage(h: int, amount: float, source: int, weapon: int) -> void:
	var st: Dictionary = host.entity_state(h)
	if st.get("invincible", false) or is_dead(h) or amount <= 0.0:
		return
	_record(h, source, weapon)
	if h == host.player_handle():
		stats.player_damage += amount
		var ph = _player_health()
		if ph != null:
			ph.damage(amount)
			if ph.dead or ph.health < DEAD_BELOW:
				_died(h, source, weapon)
			return
		var a := minf(float(st.get("armour", 0.0)), amount)
		st["armour"] = float(st.get("armour", 0.0)) - a
		st["health"] = float(st.get("health", PED_HEALTH)) - (amount - a)
		if float(st.health) < DEAD_BELOW:
			_died(h, source, weapon)
		return
	var n: Node3D = host.entity(h)
	if n == null:
		return
	if host.is_ped(h):
		var a2 := minf(float(st.get("armour", 0.0)), amount)
		st["armour"] = float(st.get("armour", 0.0)) - a2
		var left := health(h) - (amount - a2)
		n.set_meta("qc_health", left)
		var shot := _round(h, st, source, weapon, left < DEAD_BELOW)
		if left < DEAD_BELOW:
			_died(h, source, weapon, Vector3.ZERO, shot)
		elif not shot.is_empty():
			_shot_cls().react(host, h, shot, false)
	else:
		st["health"] = float(st.get("health", 1000.0)) - amount

func _record(h: int, source: int, weapon: int) -> void:
	var st: Dictionary = host.entity_state(h)
	st.get_or_add("damaged_by", {})[source] = weapon
	st["last_damage"] = [source, weapon, host.vm.frame]
	if source != 0 and host.is_ped(source):
		st.get_or_add("damaged_by", {})[-1] = weapon  # any ped

## The rules of who reacts to a bullet with its body (loaded at the first shot: _cls).
static var _shot_rules: GDScript
static func _shot_cls() -> GDScript:
	if _shot_rules == null:
		_shot_rules = load("res://scripts/script_vm/script_shot.gd")
	return _shot_rules

## The round of a damage() that its body takes ([]: none, or it stays on its clips): any lethal one, else the player's.
func _round(h: int, st: Dictionary, source: int, weapon: int, kills: bool) -> Array:
	if source == 0 or not kills and source != host.player_handle() or not host.is_inside_tree() \
			or not _shot_cls().allowed(host, h, st, kills):
		return []
	return _shot_cls().round_of(host, h, source, weapon)

## The player's gun killed a script ped (CombatDeath.kill's hook): keep the body, record the death.
func _on_kill(dir: Vector3, h: int) -> void:
	var n: Node3D = host.entity(h)
	var shot: Array = n.get_meta("qc_shot", []) if n != null else []
	if not shot.is_empty() and not _shot_cls().allowed(host, h, host.entity_state(h), true):
		shot = []
	_died(h, host.player_handle(), host.entity_state(host.player_handle()).get("weapon", 0), dir, shot)

## `shot`: the round its body falls to (script_shot.gd react's; []: the clip).
func _died(h: int, source: int, weapon: int, dir := Vector3.ZERO, shot := []) -> void:
	var st: Dictionary = host.entity_state(h)
	if st.has("death"):
		return
	st["death"] = {"source": source, "weapon": weapon, "frame": host.vm.frame}
	st.erase("combat")
	host.mark_dead(h, true)
	stats.kills += 1
	if h == host.player_handle():
		return  # the player's death: PlayerHealth / DeathFlow and the mission's own fail check
	var n: Node3D = host.entity(h)
	if n == null:
		return
	n.set_meta("qc_dead", true)
	if n.get_meta("qc_health", PED_HEALTH) >= DEAD_BELOW:
		n.set_meta("qc_health", 0.0)
	host.clear_tasks(h)
	for k in ["move", "waypoint", "climb", "seq_id", "sequence_step", "seq_running", "reaction", "ragdoll"]:
		st.erase(k)   # (what only the living do; "group" stays: a script that revives him finds him in it)
	var gun = st.get("gun_node")
	if is_instance_valid(gun) and gun is Node:   # (in this order: `is` on a freed gun left the function, and the dead man standing)
		(gun as Node).queue_free()
	st.erase("gun_node")
	if not shot.is_empty() and _shot_cls().react(host, h, shot, true):
		return   # (its body falls)
	if st.has("body") and st["body"].call("die"):
		return   # (killed by the script while it staggers)
	death_clip(h, dir)

## The fall of 0.1: the game's dam_ko@shot torso clip away from the shot, held at its last frame (when exported).
func death_clip(h: int, dir: Vector3) -> void:
	var n: Node3D = host.entity(h)
	if n == null:
		return
	var clip := "ko_shot_torso_f"
	if dir != Vector3.ZERO and n.is_inside_tree():
		var local := n.global_basis.inverse() * dir
		clip = "ko_shot_torso_b" if local.z < 0.0 else "ko_shot_torso_f"
	if ClipDicts.has_clip(DEATH_DICT, clip):
		host.play_anim(h, DEATH_DICT, clip, 1.0, -1, 2)
	elif n.is_inside_tree():
		host.gap("death clip", DEATH_DICT)

# -- relationships ---------------------------------------------------------------------------------------------
func group_of(h: int) -> int:
	if h == host.player_handle():
		return int(host.entity_state(h).get("rel_group", PLAYER_GROUP))
	return int(host.entity_state(h).get("rel_group", 0))

func relationship(a: int, b: int) -> int:
	var ga := YscVm.wrap32(group_of(a))
	var gb := YscVm.wrap32(group_of(b))
	if ga == gb and ga != 0:
		return 0
	return int(host.relationships.get("%d|%d" % [ga, gb], 255))

func hates(a: int, b: int) -> bool:
	return relationship(a, b) == REL_HATE

# -- fighting --------------------------------------------------------------------------------------------------
## TASK_COMBAT_PED / _HATED_TARGETS / TASK_SHOOT_AT_COORD: the ped's combat order (replaces its tasks).
func order(h: int, c: Dictionary, from_sequence := false) -> void:
	if h == 0:  # inside OPEN_SEQUENCE_TASK: a step of the sequence being built
		for id in host.sequences:
			if host.sequences[id].get("open", false):
				host.sequences[id].get_or_add("tasks", []).push_back(["combat", c])
				return
		return
	if is_dead(h):
		return
	if not from_sequence:
		host.cancel_sequence(h)
	var st: Dictionary = host.entity_state(h)
	c = c.duplicate()
	c["gap"] = rng.randf_range(0.4, 1.2)
	c["since"] = host.vm.time_ms
	c["seen"] = host.vm.time_ms
	st["combat"] = c
	st.erase("move")
	st.erase("waypoint")
	if not from_sequence:
		host.give_task(h, ["combat", c.get("kind", "")])

func in_combat(h: int) -> bool:
	return host.entity_state(h).has("combat") and not is_dead(h)

func _pos(h: int) -> Vector3:
	var n: Node3D = host.entity(h)
	if n == null:
		return Vector3.INF
	var p := NativesWorld.gpos(n)
	if host.is_ped(h):
		p.y += NativesWorld.PED_ROOT_HEIGHT
	return p

## The nearest living entity `h` hates within `radius` m (0 when none).
func hated_target(h: int, radius: float) -> int:
	var at := _pos(h)
	var best := 0
	var bd := radius
	var cands: Array = [host.player_handle()]
	for k in host.entity_handles():
		if host.is_ped(k) and k != h and k != host.player_handle():
			cands.push_back(k)
	for k in cands:
		if is_dead(k) or not hates(h, k):
			continue
		var d := at.distance_to(_pos(k))
		if d < bd:
			bd = d
			best = k
	return best

func tick(delta: float) -> void:
	# the player comes back to life (DeathFlow's respawn, a script's SET_ENTITY_HEALTH): clear its death
	var ph: int = host.player_handle()
	if host.entity_state(ph).has("death") and not is_dead(ph):
		host.entity_state(ph).erase("death")
		host.mark_dead(ph, false)
	elif not host.entity_state(ph).has("death") and is_dead(ph):
		_died(ph, 0, 0)  # killed by something outside the scripts (police, a fall, a crash)
	if not _arm_wait.is_empty():
		_arm_step()
	for h in host.active_handles():
		if not host._state.has(h):
			continue
		var st: Dictionary = host._state[h]
		if not st.has("combat"):
			continue
		if host.entity(h) == null or is_dead(h):
			st.erase("combat")
			continue
		if st.has("body"):
			continue   # (its body reacts to a shot: the fight goes on after it)
		_fight(h, st, st["combat"], delta)

func _fight(h: int, st: Dictionary, c: Dictionary, delta: float) -> void:
	var n: Node3D = host.entity(h)
	var kind := String(c.get("kind", ""))
	var aim := Vector3.INF
	var target := 0
	if kind == "coord":
		aim = c["pos"]
		if host.vm.time_ms - int(c.since) > int(c.get("ms", 0)) and int(c.get("ms", 0)) >= 0:
			st.erase("combat")
			_task_done(h, "combat")
			return
	else:
		target = int(c.get("target", 0))
		if kind == "hated":
			if target == 0 or is_dead(target) or not hates(h, target):
				target = hated_target(h, float(c.get("radius", 50.0)))
				c["target"] = target
			if int(c.get("ms", -1)) >= 0 and host.vm.time_ms - int(c.since) > int(c.ms):
				st.erase("combat")
				_task_done(h, "combat")
				return
		if target == 0 or is_dead(target):
			# the game's combat task ends once its target is down / no hated target is left (INFERRED: 2 s)
			if kind == "ped" or host.vm.time_ms - int(c.get("seen", c.since)) > NO_TARGET_MS:
				st.erase("combat")
				_task_done(h, "combat")
			return
		c["seen"] = host.vm.time_ms
		aim = _pos(target)
	var me := _pos(h)
	var flat := Vector2(aim.x - me.x, aim.z - me.z)
	if flat.length() > 0.01:
		NativesWorld.set_gyaw(n, atan2(-flat.x, -flat.y))
	# where to stand: its defensive sphere, else within ATTACK_M of the target
	var goal := Vector3.INF
	var sphere: Array = st.get("defensive_sphere", [])
	if not sphere.is_empty() and Vector2(me.x - sphere[0].x, me.z - sphere[0].z).length() > float(sphere[1]):
		goal = sphere[0]
	elif sphere.is_empty() and kind != "coord" and flat.length() > ATTACK_M:
		goal = aim
	if goal != Vector3.INF and not st.has("vehicle"):
		var d := Vector2(goal.x - me.x, goal.z - me.z)
		var step := minf(RUN_MPS * delta, d.length())
		var np := NativesWorld.gpos(n) + Vector3(d.x, 0.0, d.y).normalized() * step
		NativesWorld.set_gpos(n, np)
		st["speed"] = step / maxf(delta, 1e-4)
	else:
		st["speed"] = 0.0
	var weapon := int(st.get("weapon", UNARMED))
	var wname := weapon_name(weapon)
	var info := WeaponData.get_info(wname) if wname != "" else {}
	_pose_fighter(h, st, c, delta, info.is_empty())
	if info.is_empty() or String(info.get("fire_type", "")) in ["MELEE", "NONE"]:
		return  # unarmed / melee: the gun fight only (melee peds stand their ground)
	c["gap"] = float(c.get("gap", 0.0)) - delta
	if float(c.gap) > 0.0:
		return
	c["gap"] = float(info.get("time_between_shots", 0.4)) * SHOT_GAP_K * rng.randf_range(0.8, 1.6)
	c["fired_t"] = float(c.get("pose_t", 0.0))
	_shot(h, n, info, me, aim, target)

func _shot(h: int, n: Node3D, info: Dictionary, me: Vector3, aim: Vector3, target: int) -> void:
	stats.shots += 1
	var muzzle := me + Vector3(0, 0.35, 0)
	var gun = host.entity_state(h).get("gun_node")
	if is_instance_valid(gun) and gun is Node3D:
		muzzle = (gun as Node3D).global_transform * (WeaponData.bone(info, "Gun_Muzzle").get("pos", Vector3.ZERO) as Vector3)
	if n.is_inside_tree():
		var fx: Dictionary = info.get("fx", {})
		if str(fx.get("FlashFx", "")) != "":
			_cls("held_weapon").start_fx(n, str(fx["FlashFx"]), Transform3D(_cls("combat_hits")._basis_y((aim - muzzle).normalized()), muzzle))
		_cls("weapon_audio").play_fire(n, info, muzzle)
	if target == 0:
		return
	var acc := clampi(int(host.entity_state(h).get("accuracy", DEFAULT_ACCURACY)), 0, 100) / 100.0
	if target == host.player_handle():
		acc *= VS_PLAYER_K
	if rng.randf() < acc:
		stats.hits += 1
		damage(target, damage_at(info, muzzle.distance_to(aim)), h, YscVm.wrap32(YscVm.joaat(String(info.get("name", "")).to_lower())))
	elif n.is_inside_tree():
		_cls("weapon_audio").npc_miss(n, info, muzzle, aim)

const AIM_DICT := "weapons@pistol@"     ## the game's pistol aim / fire set (PedCombat uses the same for ambient peds)
const FIRE_HOLD_S := 0.25                ## the fire clip's recoil part, then back to the aim loop (INFERRED)

## The fighter's body: the run cycle while it moves, else the pistol aim loop and a fire clip after each shot (the
## game picks aim_low / med / high by the target's pitch; the medium one here). Script peds only, when built.
func _pose_fighter(h: int, st: Dictionary, c: Dictionary, delta: float, unarmed: bool) -> void:
	var p := host.script_ped(h) as ScriptPed
	if p == null or not p.built:
		return
	var sp := float(st.get("speed", 0.0))
	if sp > 0.1 or unarmed:
		p.locomote(sp, delta)
		return
	c["pose_t"] = float(c.get("pose_t", 0.0)) + delta
	var fired := float(c.get("fired_t", -1.0))
	if fired >= 0.0 and float(c.pose_t) - fired < FIRE_HOLD_S and ClipDicts.has_clip(AIM_DICT, "fire_med"):
		p.pose_clip(AIM_DICT, "fire_med", float(c.pose_t) - fired)
	elif ClipDicts.has_clip(AIM_DICT, "aim_med_loop"):
		p.pose_clip(AIM_DICT, "aim_med_loop", fmod(float(c.pose_t), maxf(ClipDicts.clip_length(AIM_DICT, "aim_med_loop"), 0.1)))

## A combat step inside a sequence finished: the sequence moves on (natives_waypoints runs sequences).
func _task_done(h: int, _kind: String) -> void:
	var st: Dictionary = host.entity_state(h)
	var tasks: Array = st.get("tasks", [])
	for i in range(tasks.size() - 1, -1, -1):
		if tasks[i] is Array and tasks[i][0] == "combat":
			tasks.remove_at(i)
	st["combat_done"] = host.vm.frame

## The ped's weapon model in its right hand (PH_R_Hand, as PedCombat.arm does for ambient peds).
## Stall frames (11-11): a script ped's gun whose model is not in the weapons' cache was parsed in the script's tick
## (HeldWeapon.load_glb: the glTF and its textures on the main thread). The jet's `scripts.vm` frame over Fort Zancudo
## is this: re_ArmyBase's GIVE_WEAPON_TO_PED, the assault rifle parsed in 120-124 ms on the desktop (a 129-143 ms frame;
## 200 ms on the headset). In the game (FrameProbe.installed) the model is now asked for on the weapons' worker
## (HeldWeapon.preload_models) and the ped gets the gun in the first frame it is in (_arm_step, each tick): the model
## shows when its parse ends, as before, without the frame waiting for it. The ped's weapon state, its shots and
## their damage do not wait (a shot before the model is in leaves from the ped, as for a ped with no gun node).
## QC_OLD_ARM_SYNC=1: parsed in the tick, as before.
static var OLD_ARM_SYNC := OS.get_environment("QC_OLD_ARM_SYNC") == "1"
var _arm_wait := {}     ## ped handle -> the WEAPON_* name whose model is being parsed
var arm_staged := 0     ## (tests, measurement) guns that waited for their model

func _arm_step() -> void:
	for h in _arm_wait.keys():
		var wname := str(_arm_wait[h])
		var n: Node3D = host.entity(h)
		if n == null or n.get_meta("qc_dead", false) or weapon_name(int(host.entity_state(h).get("weapon", UNARMED))) != wname:
			_arm_wait.erase(h)   # (gone, dead, or holding something else by now: that change asked for its own model)
			continue
		var info := WeaponData.get_info(wname)
		if not info.has("glb") or _cls("held_weapon").models_ready([str(info["glb"])]):
			_arm_wait.erase(h)
			arm(h)

func arm(h: int) -> void:
	var p := host.script_ped(h) as ScriptPed
	var st: Dictionary = host.entity_state(h)
	var wname := weapon_name(int(st.get("weapon", UNARMED)))
	var old = st.get("gun_node")
	if is_instance_valid(old) and old is Node:   # (12-24: `is` on a freed gun is a script error: the new gun never came)
		if String((old as Node).get_meta("weapon", "")) == wname:
			return
		(old as Node).queue_free()
	st.erase("gun_node")
	if p == null or not p.built or p.skeleton == null or wname == "" or p.skeleton.find_bone("PH_R_Hand") < 0:
		return
	var info := WeaponData.get_info(wname)
	if not info.has("glb"):
		return
	# (stall frames 11-11) a model not parsed yet is parsed on the weapons' worker; the gun comes when it is in (_arm_step)
	if not OLD_ARM_SYNC and FrameProbe.installed and not _cls("held_weapon").models_ready([str(info["glb"])]):
		_cls("held_weapon").preload_models([str(info["glb"])])
		_arm_wait[h] = wname
		arm_staged += 1
		return
	_arm_wait.erase(h)
	var m: Node3D = _cls("held_weapon").load_glb(info["glb"])
	if m == null:
		return
	var ba := BoneAttachment3D.new()
	ba.bone_name = "PH_R_Hand"
	p.skeleton.add_child(ba)
	m.basis = _cls("weapon_grip").model_in_ph_for(info)
	m.position = -(m.basis * (WeaponData.bone(info, "Gun_GripR").get("pos", Vector3.ZERO) as Vector3))
	ba.add_child(m)
	ba.set_meta("weapon", wname)
	st["gun_node"] = ba
