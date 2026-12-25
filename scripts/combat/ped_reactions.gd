class_name PedReactions
extends Node
## Ambient peds reacting to combat (combat d): the game's event decision makers (events.meta, exported by
## converter/ped_reactions.py to gamedata/weapons/reactions.json) pick each ped's response to the player's
## gunfire, aiming and explosions; the cower clips are the game's code cower scenario's
## (amb@code_human_cower[_stand]@<gender>@enter / base / exit / exit_flee).
##
## Events raised (the source is the player):
##   EVENT_SHOT_FIRED                peds within SHOT_HEAR_M of an unsilenced shot
##   EVENT_SHOT_FIRED_WHIZZED_BY     peds within WHIZZ_M of a bullet's path
##   EVENT_SHOT_FIRED_BULLET_IMPACT  peds within IMPACT_M of where it hit
##   EVENT_DAMAGE                    the ped hit and still alive
##   EVENT_SHOCKING_SEEN_PED_KILLED  peds within SEEN_KILL_M of a ped killed
##   EVENT_EXPLOSION                 peds within EXPLOSION_HEAR_M
##   EVENT_GUN_AIMED_AT              the ped the player's gun points at (within AIM_M, AIM_CONE_DEG)
## (perception ranges INFERRED: the game's own come from shockingevents.ymt and the perception code, unread)
##
## Decision: the ped's decision maker (DEFAULT for ambient peds) -> the event's response -> its decisions in
## order; one applies when its flags allow an on-foot ped whose source is the (hostile, valid) player, the
## source's squared distance is within DistanceMinSq..MaxSq, and a roll passes Chance_SourcePlayer.
## Tasks (INFERRED from the task names, for unarmed civilians):
##   RESPONSE_TASK_THREAT / _COMBAT / _FLEE     flee: run away from the source along the walk network
##   RESPONSE_TASK_EXPLOSION                    crouched cower (enter, base) for EXPLOSION_COWER_S, then flee
##   RESPONSE_TASK_GUN_AIMED_AT / _HANDS_UP     standing cower while aimed at; AIM_RELEASE_S after the aim
##                                              leaves, exit_flee and flee
##   RESPONSE_TASK_SHOCKING_EVENT_HURRY_AWAY    the population's own walk-away (AmbientPed.AWAY)
##   others (head track, watch ...)             nothing yet
## A fleeing ped returns to wandering FLEE_SAFE_M from the source or after FLEE_MAX_S.
## Round 2 (PedCombat, ped_combat.json): each ped's own decision maker (peds.ymt DecisionMakerName; DEFAULT when
## events.meta's export lacks it); RESPONSE_TASK_THREAT / _COMBAT roll the ped's bravery: fight (PedCombat drives
## it) or flee; fighters and writhing peds take no further events here; injured peds flee with the injured clips.

const SHOT_HEAR_M := 60.0
const WHIZZ_M := 2.0
const IMPACT_M := 5.0
const SEEN_KILL_M := 40.0
const EXPLOSION_HEAR_M := 60.0
const AIM_M := 25.0
const AIM_CONE_DEG := 4.0
## the events a fist fighter takes as the player's gun (PedCombat.armed_threat; EVENT_DAMAGE counts while the player
## holds a gun: a gunshot wound)
const GUN_EVENTS := ["EVENT_SHOT_FIRED", "EVENT_SHOT_FIRED_WHIZZED_BY", "EVENT_SHOT_FIRED_BULLET_IMPACT",
	"EVENT_GUN_AIMED_AT", "EVENT_DAMAGE"]
const FLEE_SAFE_M := 70.0
const FLEE_MAX_S := 25.0
const EXPLOSION_COWER_S := 2.5
const AIM_RELEASE_S := 2.0
const REACT := 100   ## the ped's state while we drive it (the population leaves other states alone)
const PATH := "res://gamedata/weapons/reactions.json"
const DIR := "res://gamedata/weapons"

enum Task { NONE, FLEE, COWER, COWER_STAND, HURRY, STAGGER }

static var _instance: PedReactions
static var _doc: Dictionary = {}
static var _libs: Dictionary = {}   ## "crouch_male" ... -> AnimationLibrary (enter, base, exit, exit_flee, flinch)

var _pop_ref: WeakRef
var active: Dictionary = {}   ## AmbientPed -> {task, source: Vector3, t, aim_t, phase, prev}
var rng := RandomNumberGenerator.new()
var stats := {"events": 0, "reactions": 0}

static func of(n: Node) -> PedReactions:
	if _instance != null and is_instance_valid(_instance):
		return _instance
	var tree: SceneTree = n.get_tree() if n != null and n.is_inside_tree() else Engine.get_main_loop() as SceneTree
	var r := PedReactions.new()
	r.name = "PedReactions"
	r.rng.randomize()
	if tree != null:
		tree.root.add_child.call_deferred(r)
	_instance = r
	return r

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

static func _ensure() -> void:
	_commit_warm()
	if not _doc.is_empty() or not exists():
		return
	if _warm_task >= 0:
		return   # the worker is reading it: never parsed on the main thread meanwhile (see warm)
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if d is Dictionary:
		_doc = d

## Combat round 6 (the 10-19 20:52 headset session: "the game seems to slow down when I pull out my gun on peds and
## they switch to their cower animation"; the perf log's `weapons.aim` 8,553 ms and 8,078 ms): the first gun aimed
## at a ped parsed reactions.json and loaded the cower clips (text resources) inside the frame. Now the document is
## parsed on a worker at startup (PlayerWeapons._ready) and the four cower libraries' clips (crouch / stand x male /
## female) come in through ClipFeed's threaded requests (loader jam 10-30: the worker load()ed them, holding a loader
## thread for 460-550 s on the headset); until they are in, peds do not react (ready()), and nothing is ever loaded
## on the main thread in play.
static var _warm_task := -1
static var _warm_mutex := Mutex.new()
static var _warm_out: Array = []   ## [doc] from the worker
static var _cower_wait: Array = [] ## the cower clips' paths still coming in (ClipFeed)

static func warm() -> void:
	if _warm_task >= 0 or not _doc.is_empty() or not exists():
		return
	_warm_task = LoaderWatch.add_task(func() -> void:
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		var doc: Dictionary = d if d is Dictionary else {}
		_warm_mutex.lock()
		_warm_out = [doc]
		_warm_mutex.unlock(), false, "ped reactions")

## The worker's result into the caches (main thread; no wait: only once the task is done), then the cower clips
## requested; the libraries built once they are all in.
static func _commit_warm() -> void:
	if _warm_task >= 0 and WorkerThreadPool.is_task_completed(_warm_task):
		FrameProbe.wait_task(_warm_task, "ped_reactions")
		_warm_task = -1
		_warm_mutex.lock()
		var out := _warm_out
		_warm_out = []
		_warm_mutex.unlock()
		if out.size() == 1:
			if _doc.is_empty():
				_doc = out[0]
			for kind in ["crouch", "stand"]:
				for female in [false, true]:
					_cower_wait.append_array(_cower_paths(_doc, kind, female).values())
			ClipFeed.want(_cower_wait)
	if not _cower_wait.is_empty() and not _cower_wait.any(func(p: String) -> bool: return ClipFeed.pending(p)):
		_cower_wait = []
		for kind in ["crouch", "stand"]:
			for female in [false, true]:
				var key := "%s_%s" % [kind, "female" if female else "male"]
				if not _libs.has(key):
					_libs[key] = _build_cower(_doc, kind, female)

## False while the startup warm-up is still loading (the reactions wait for it).
static func ready() -> bool:
	_commit_warm()
	return _warm_task < 0 and _cower_wait.is_empty()

## clip name -> path of one cower library's clips.
static func _cower_paths(doc: Dictionary, kind: String, female: bool) -> Dictionary:
	var out := {}
	var base := "amb@code_human_cower%s@%s@" % ["_stand" if kind == "stand" else "", "female" if female else "male"]
	var clips: Dictionary = doc.get("clips", {})
	for part in ["enter", "base", "exit", "react_cowering"]:
		var d: Dictionary = clips.get(base + part, {})
		for cn in d:
			out[str(cn)] = DIR.path_join(str(d[cn]["file"]))
	return out

## (main thread: the files taken from ClipFeed, or read now without waiting on the loader queue)
static func _build_cower(doc: Dictionary, kind: String, female: bool) -> AnimationLibrary:
	var lib := AnimationLibrary.new()
	var paths := _cower_paths(doc, kind, female)
	for cn in paths:
		var a := ClipFeed.now(paths[cn]) as Animation
		if a != null:
			lib.add_animation(cn, a)
	return lib

## The cower clips as a library: kind "crouch" (amb@code_human_cower) or "stand" (_stand), per gender.
static func cower_library(kind: String, female: bool) -> AnimationLibrary:
	var key := "%s_%s" % [kind, "female" if female else "male"]
	_commit_warm()
	if _libs.has(key):
		return _libs[key]
	if _warm_task >= 0 or not _cower_wait.is_empty():
		return AnimationLibrary.new()   # (still loading: nothing played, nothing cached)
	_ensure()
	var lib := _build_cower(_doc, kind, female)
	_libs[key] = lib
	return lib

# -- events -------------------------------------------------------------------------------------------------------

func _peds() -> Array:
	var out: Array = []
	# (the population found once: find_child walked the whole scene tree on every aim check, 5 a second)
	var pop: Node = _pop_ref.get_ref() as Node if _pop_ref != null else null
	if pop == null and is_inside_tree():
		pop = get_tree().root.find_child("Peds", true, false)
		_pop_ref = weakref(pop) if pop != null else null
	if pop is PedPopulation:
		for p in (pop as PedPopulation).peds:
			if is_instance_valid(p) and not p.model.begins_with("a_c_") and not p.get_meta("qc_dead", false) \
					and p.state != AmbientPed.DRIVER and not p.gone:
				out.append(p)
	return out

func _pop() -> PedPopulation:
	var pop: Node = _pop_ref.get_ref() as Node if _pop_ref != null else null
	if pop == null and is_inside_tree():
		pop = get_tree().root.find_child("Peds", true, false)
		_pop_ref = weakref(pop) if pop != null else null
	return pop as PedPopulation

## A gunshot from `muzzle` along `dir` to `hit_pos` (or its full range): shot fired, whizzed by, bullet impact.
## `shooter`: who fired (null: the player). Combat round 10-27: the peds' and the officers' own shots were raised as
## the player's, so every ped within SHOT_HEAR_M of a fighting hillbilly took up the fight against the player and its
## shots pulled in the next ring (the 10-26 18:30 session, Sandy Shores: ped_combat.gun the top section within 7 s
## of the player's pistol coming out, 62 peds about). Now the event's source is the shooter: peds friendly with it
## (relationships.dat: its own gang, Like / Respect) ignore it where the decision says InvalidIfFriendlyWithTarget,
## the others roll the decision's Chance_SourceFriend / _SourceThreat / _SourceOther (not _SourcePlayer) and flee.
func shot(muzzle: Vector3, dir: Vector3, end: Vector3, silenced: bool, hit_ped: Node3D = null, shooter: Node3D = null) -> void:
	# animals round 10-27: the animals hear it through their own decision makers (AmbientAnimals)
	if AmbientAnimals.instance != null:
		AmbientAnimals.instance.on_shot(muzzle, end, silenced, hit_ped, shooter)
	# ped respawn under gunfire (11-10): the population holds its ambient spawns back around the shot
	var gpop := _pop()
	if gpop != null:
		if not silenced:
			gpop.note_gunfire(muzzle)
		gpop.note_gunfire(end, PedPopulation.GUNFIRE_HIT_R)
	for p in _peds():
		if p == hit_ped or p == shooter:
			continue
		var c: Vector3 = (p as Node3D).global_position + Vector3.UP * 1.0
		var seg := end - muzzle
		var t := clampf((c - muzzle).dot(seg) / maxf(seg.length_squared(), 1e-6), 0.0, 1.0)
		if c.distance_to(muzzle + seg * t) < WHIZZ_M:
			_react(p, "EVENT_SHOT_FIRED_WHIZZED_BY", muzzle, shooter, shooter)
		elif c.distance_to(end) < IMPACT_M:
			_react(p, "EVENT_SHOT_FIRED_BULLET_IMPACT", muzzle, shooter, shooter)
		elif not silenced and c.distance_to(muzzle) < SHOT_HEAR_M:
			_react(p, "EVENT_SHOT_FIRED", muzzle, shooter, shooter)

## A ped hit and still alive (EVENT_DAMAGE), or killed (others nearby: seen ped killed). `by`: who did it (null: the
## player; else a car of the traffic, a ped). Combat round 10-27: a ped knocked down by a traffic car raised
## EVENT_DAMAGE from the player, and its RESPONSE_TASK_COMBAT then fought the player.
func ped_hit(ped: Node3D, source: Vector3, killed: bool, by: Node3D = null) -> void:
	if not killed and AmbientAnimals.of_ped(ped):
		if AmbientAnimals.instance != null:
			AmbientAnimals.instance.damaged(ped as AmbientPed, source, by)
		return
	if killed:
		active.erase(ped)
		var pc: PedCombat = PedCombat.of(self) if PedCombat.exists() else null
		for p in _peds():
			if p != ped and (p as Node3D).global_position.distance_to(ped.global_position) < SEEN_KILL_M:
				# a fighter whose buddy is killed may lose heart (pedpersonality FleeDuringCombat)
				if pc != null and by == null and pc.is_fighting(p) and friendly(rel_group(p), rel_group(ped)):
					pc.buddy_killed(p, source)
				_react(p, "EVENT_SHOCKING_SEEN_PED_KILLED", source, by, ped)
	elif ped is AmbientPed:
		_react(ped as AmbientPed, "EVENT_DAMAGE", source, by, by)

# -- relationships (combat round 10-27) -------------------------------------------------------------------------------

## The relationship group of an event's entity: null is the player (PLAYER), the dispatch's officers COP, a ped model
## its peds.ymt RelationshipGroup (ped_combat.json "rel_group"), anything else (a car of the traffic) CIVMALE.
static func rel_group(n: Node) -> String:
	if n == null:
		return "PLAYER"
	if n.is_in_group("qc_police"):
		return "COP"
	var m := str(n.get("model")) if "model" in n else ""
	var g := str(PedCombat.model_info(m).get("rel_group", "")) if m != "" and PedCombat.exists() else ""
	return g if g != "" else "CIVMALE"

## How group `a` feels about group `b` (relationships.dat; a pair the file does not list is Neutral: CIVMALE's
## respect for its own group is commented out there, so civilians are not each other's friends).
static func relation(a: String, b: String) -> String:
	var rel: Dictionary = (PedCombat.doc().get("relationships", {}) as Dictionary).get("relations", {}) if PedCombat.exists() else {}
	return str((rel.get(a, {}) as Dictionary).get(b, "Neutral"))

## Friendly: Like or Respect (INFERRED: the game's acquaintance types above Neutral).
static func friendly(a: String, b: String) -> bool:
	return relation(a, b) in ["Like", "Respect"]

func explosion(pos: Vector3) -> void:
	if AmbientAnimals.instance != null:
		AmbientAnimals.instance.on_explosion(pos)
	var gpop := _pop()
	if gpop != null:
		gpop.note_gunfire(pos)
	for p in _peds():
		if (p as Node3D).global_position.distance_to(pos) < EXPLOSION_HEAR_M:
			_react(p, "EVENT_EXPLOSION", pos)

## The player's gun pointing along `dir` from `from`: the ped nearest the line within the cone is aimed at.
func aim(from: Vector3, dir: Vector3) -> void:
	var best: AmbientPed = null
	var best_d := AIM_M
	var cos_cone := cos(deg_to_rad(AIM_CONE_DEG))
	for p in _peds():
		var c: Vector3 = (p as Node3D).global_position + Vector3.UP * 1.1
		var v := c - from
		var d := v.length()
		if d < best_d and d > 0.5 and v.normalized().dot(dir.normalized()) > cos_cone:
			best_d = d
			best = p
	if best != null:
		var a: Dictionary = active.get(best, {})
		if not a.is_empty() and int(a["task"]) == Task.COWER_STAND:
			a["aim_t"] = 0.0
		else:
			_react(best, "EVENT_GUN_AIMED_AT", from)

## The decision maker's choice for an event (the task name, or ""). `chance`: the decisions' column for the event's
## source ("chance_player", "chance_friend", "chance_threat", "chance_other": chance_column); `friend_target`: the
## ped is friendly with the event's target (the shooter of a shot, the victim of a killing), for the decisions'
## ValidOnlyIfFriendlyWithTarget / InvalidIfFriendlyWithTarget flags (before 10-27 the first kind was always
## skipped and the second ignored).
func decide(event: String, dist_sq: float, dm := "DEFAULT", chance := "chance_player", friend_target := false) -> String:
	_ensure()
	var r: Dictionary = _doc.get("decision_makers", {}).get(dm, {}).get(event, {})
	for d in r.get("decisions", []):
		var f: Array = d.get("flags", [])
		if not "ValidOnFoot" in f:
			continue
		if "ValidOnlyInComplexScenario" in f or "ValidOnlyIfSourceIsInvalid" in f \
				or "ValidOnlyIfSourceEntityIsOtherEntity" in f or "ValidOnlyInCrosswalk" in f:
			continue
		if ("ValidOnlyIfFriendlyWithTarget" in f and not friend_target) or ("InvalidIfFriendlyWithTarget" in f and friend_target):
			continue
		var mn := float(d.get("dist_min_sq", -1.0))
		var mx := float(d.get("dist_max_sq", -1.0))
		if (mn >= 0.0 and dist_sq < mn) or (mx >= 0.0 and dist_sq > mx):
			continue
		if rng.randf() >= float(d.get(chance, 0.0)):
			continue
		return str(d.get("task", ""))
	return ""

## The decisions' chance column for an event raised by `by` (null: the player) as `p` sees it: Chance_SourcePlayer,
## _SourceFriend (Like / Respect), _SourceThreat (Hate) or _SourceOther.
static func chance_column(p: Node, by: Node3D) -> String:
	if by == null:
		return "chance_player"
	var mine := rel_group(p)
	var theirs := rel_group(by)
	if friendly(mine, theirs):
		return "chance_friend"
	if relation(mine, theirs) == "Hate":
		return "chance_threat"
	return "chance_other"

## `by`: the event's source entity (null: the player); `target`: the entity the decisions' friendly-with-target flags
## look at (the shooter of a shot, the victim of a killing; null: the player).
func _react(p: AmbientPed, event: String, source: Vector3, by: Node3D = null, target: Node3D = null) -> void:
	if not ready():
		return   # (the startup warm-up still loading: see warm)
	if p.state == AmbientPed.DRIVER:
		return   # (12-25: a driver in his seat: his car reacts, TrafficPopulation)
	if ShotTuning.on and p.is_in_group("qc_police"):
		return   # (12-25: PoliceDispatch has him; hit, he became a street fighter as well, and the two drove him in turn)
	if p.state == 102 or p.state == 103:
		return   # (diving from a car / a ragdoll: PedImpacts / RagdollPool raise EVENT_DAMAGE when it is up again)
	stats["events"] += 1
	var pc: PedCombat = PedCombat.of(self) if PedCombat.exists() else null
	# a fist fighter facing the player's gun breaks off and flees (PedCombat.armed_threat: combatbehaviour.meta,
	# pedpersonality ThreatResponseArmed)
	if pc != null and by == null and event in GUN_EVENTS and pc.armed_threat(p, source):
		return
	if pc != null and (pc.is_fighting(p) or pc.is_writhing(p)):
		return
	var dm := "DEFAULT"
	if pc != null:
		dm = PedCombat.decision_maker(p.model)
		_ensure()
		if not (_doc.get("decision_makers", {}) as Dictionary).has(dm):
			dm = "DEFAULT"
	var friend_t := friendly(rel_group(p), rel_group(target))
	var task := decide(event, p.global_position.distance_squared_to(source), dm, chance_column(p, by), friend_t)
	if by != null and task in ["RESPONSE_TASK_THREAT", "RESPONSE_TASK_COMBAT"]:
		task = "RESPONSE_TASK_FLEE"   # (a threat from another ped: fled; peds do not fight each other here, INFERRED)
	var kind := Task.NONE
	match task:
		"RESPONSE_TASK_THREAT", "RESPONSE_TASK_COMBAT", "RESPONSE_TASK_FLEE":
			kind = Task.FLEE
		"RESPONSE_TASK_EXPLOSION":
			kind = Task.COWER
		"RESPONSE_TASK_GUN_AIMED_AT", "RESPONSE_TASK_HANDS_UP":
			kind = Task.COWER_STAND
		"RESPONSE_TASK_SHOCKING_EVENT_HURRY_AWAY":
			kind = Task.HURRY
	if kind == Task.NONE:
		return
	if pc != null and task in ["RESPONSE_TASK_THREAT", "RESPONSE_TASK_COMBAT"] and pc.threat(p):
		active.erase(p)
		return
	var cur: Dictionary = active.get(p, {})
	if cur.has("shot"):
		cur["source"] = source   # (shot_clip: the hit's clip plays out first)
		return
	if not cur.is_empty():
		# already reacting: a flight goes on from the new source; cowering peds stay put unless told to flee
		cur["source"] = source
		if int(cur["task"]) == Task.FLEE or kind != Task.FLEE:
			cur["t"] = 0.0
			return
	_start(p, kind, source)

func _start(p: AmbientPed, kind: int, source: Vector3) -> void:
	if ShotTuning.on and RagdollPool.then(p, _start.bind(p, kind, source)):
		active.erase(p)
		return   # (round 3: the ragdoll has it: once it is up. RagdollPool "WHO HAS A PERSON")
	stats["reactions"] += 1
	var pop := _pop()
	if p.scenario_index >= 0 and pop != null:
		pop._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.detach_prop()
	p.player.speed_scale = 1.0
	if kind == Task.HURRY:
		var away := p.global_position - source
		away.y = 0.0
		p.state = AmbientPed.AWAY
		p.state_t = 0.0
		p.away_dir = away.normalized() if away.length() > 0.01 else -p.global_basis.z
		p.play("loco", "", "walk", 0.3)
		active.erase(p)
		return
	p.state = REACT
	p.state_t = 0.0
	active[p] = {"task": kind, "source": source, "t": 0.0, "aim_t": 0.0, "phase": "", "prev": -1}
	match kind:
		Task.FLEE:
			_flee_begin(p)
		Task.COWER, Task.COWER_STAND:
			_play_cower(p, "stand" if kind == Task.COWER_STAND else "crouch", "enter")
			active[p]["phase"] = "enter"

## (round 3) The ragdoll gives `p` back, which was in somebody's hands (REACT) when it was hit: a flight goes on with its run,
## a cowering one cowers (its clips were the ragdoll's meanwhile). False: it was only playing out a hit's clip, nobody's now.
## One in nobody's list here is its owner's again as it is (a mission character's host).
func resume(p: AmbientPed, source: Vector3) -> bool:
	var a: Dictionary = active.get(p, {})
	if a.is_empty():
		return true
	p.state = REACT
	match int(a["task"]):
		Task.FLEE:
			var t := float(a["t"])
			_flee_begin(p)
			a["t"] = t
		Task.COWER, Task.COWER_STAND:
			a["source"] = source
			a["phase"] = "base"
			_play_cower(p, "stand" if int(a["task"]) == Task.COWER_STAND else "crouch", "base")
		_:
			active.erase(p)
			return false
	return true

func _play_cower(p: AmbientPed, kind: String, clip: String) -> void:
	var lname := "cower_" + kind
	if not p.player.has_animation_library(lname):
		p.player.add_animation_library(lname, cower_library(kind, p.female))
	var key := "%s/%s" % [lname, clip]
	if p.player.has_animation(key):
		p.clip = key
		p.player.play(key, 0.15)
		p.player.seek(0.0, true)

## Stability round 7 (the 10-19 headset session: "peds still running around in circle clumps", video 1:30: eight
## fleeing peds in one knot at a crossing). Before: every ped took the walk node nearest to it and then always the
## neighbour farthest from the shooter, so peds that started together ran the same chain of nodes as one clump;
## and at a node with no neighbour farther away (a local maximum of the network) the "straight away" step lasted
## one frame before the node pulled the ped back, so it circled that node until FLEE_MAX_S. The game's flee
## (CTaskSmartFlee) runs each ped to a safe distance on its own route, apart from the others. Now each ped keeps
## its own line away (FLEE_SPREAD_RAD around the direction from the source), starts at a node ahead on that line,
## runs its own lateral offset along the segments, leaves the network straight along its line at a local maximum
## (rejoining at a node ahead and farther away, checked every FLEE_REJOIN_S), and keeps apart from other peds.
const FLEE_SPREAD_RAD := 0.5        ## INFERRED: +-29 deg
const FLEE_REJOIN_S := 0.75
const FLEE_SEP_M := 1.0

func _flee_begin(p: AmbientPed) -> void:
	var a: Dictionary = active[p]
	a["task"] = Task.FLEE
	a["t"] = 0.0
	a["phase"] = "run"
	a["jit"] = rng.randf_range(-FLEE_SPREAD_RAD, FLEE_SPREAD_RAD)
	a["rejoin_t"] = 0.0
	p.lateral = rng.randf_range(-0.9, 0.9)
	p.play("loco", "", "run", 0.2)
	var pop := _pop()
	p.node_prev = -1
	p.node_cur = -1
	p.node_next = -1
	if pop == null:
		return
	var n := _node_ahead(pop, p, _away_dir(p, a), 20.0, -INF)
	p.node_cur = n
	p.node_next = n

## The ped's own direction away from the source (flat, unit).
func _away_dir(p: AmbientPed, a: Dictionary) -> Vector3:
	var away: Vector3 = p.global_position - (a["source"] as Vector3)
	away.y = 0.0
	if away.length() < 0.01:
		away = -p.global_basis.z
	return away.normalized().rotated(Vector3.UP, float(a.get("jit", 0.0)))

## A walk node within r m that lies ahead along `away` (and farther from the source than `min_src_d`), preferring
## near ones on the line; -1 when none.
func _node_ahead(pop: PedPopulation, p: AmbientPed, away: Vector3, r: float, min_src_d: float, src := Vector3.INF) -> int:
	var best := -1
	var bs := -INF
	var here := p.global_position
	for i in pop.data.walk_near(here, r):
		if (pop.data.walk_adj[i] as Array).is_empty():
			continue
		var v: Vector3 = pop.data.walk_pos[i] - here
		v.y = 0.0
		var d := v.length()
		if d > r:
			continue
		if src != Vector3.INF and pop.data.walk_pos[i].distance_to(src) <= min_src_d:
			continue
		var al := v.normalized().dot(away) if d > 0.5 else 0.3
		if src != Vector3.INF and al < 0.4:
			continue
		var sc := al - d / r * 0.6 + rng.randf_range(0.0, 0.25)
		if sc > bs:
			bs = sc
			best = i
	return best

## The neighbour of `n` (not `prev`) farthest from the source; `n` itself when it is a dead end.
func _away_node(pop: PedPopulation, n: int, prev: int, source: Vector3) -> int:
	var best := n
	var bd := pop.data.walk_pos[n].distance_to(source)
	for m in pop.data.walk_adj[n]:
		if int(m) == prev:
			continue
		var d := pop.data.walk_pos[int(m)].distance_to(source)
		if d > bd:
			bd = d
			best = int(m)
	return best

func _process(delta: float) -> void:
	if active.is_empty():
		return
	var pop := _pop()
	for p in active.keys():
		if not is_instance_valid(p) or p.gone or p.get_meta("qc_dead", false) or (pop != null and not pop.peds.has(p)):
			active.erase(p)
			continue
		if ShotTuning.on and RagdollPool.holds(p):
			continue   # (a ragdoll has it; its node ran on without the body)
		var a: Dictionary = active[p]
		a["t"] += delta
		match int(a["task"]):
			Task.FLEE:
				_flee_step(p, a, pop, delta)
			Task.COWER, Task.COWER_STAND:
				_cower_step(p, a, delta)
			Task.STAGGER:
				# the melee hit reaction clip plays out, then the ped reacts to the damage (EVENT_DAMAGE)
				if float(a["t"]) >= p.clip_length() - 0.1 or not p.player.is_playing():
					active.erase(p)
					p.state = AmbientPed.WANDER
					_react(p, "EVENT_DAMAGE", a["source"])

## A melee hit: the struck ped plays the game's hit reaction clip (Melee: the strike's AR_hitby_* result) first.
func stagger(p: AmbientPed, clip_set: String, clip: String, source: Vector3) -> void:
	if ShotTuning.on and RagdollPool.holds(p):
		return   # (round 3: the ragdoll has it, no clip on it)
	var pop := _pop()
	if p.scenario_index >= 0 and pop != null:
		pop._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.detach_prop()
	if not CombatClips.play(p, clip_set, clip, 0.08, true):
		_react(p, "EVENT_DAMAGE", source)
		return
	var to := source - p.global_position
	p.rotation.y = atan2(-to.x, -to.z)   # struck from the front (the reaction clips face the attacker)
	p.state = REACT
	active[p] = {"task": Task.STAGGER, "source": source, "t": 0.0, "aim_t": 0.0, "phase": "", "prev": -1}

## (shot reactions 12-24; QC_OLD_SHOT_REACT=1: none, a shot far away left no mark) A ped hit beyond the ragdolls' range
## and still up: the game's own reaction clip for a hit that is not a melee one (melee results AR_hitby_<side>_no_melee,
## _moving on the move), then what it does about it. A bullet during the clip starts it again.
const SHOT_CLIP_SET := "melee@unarmed@streamed_core"
func shot_clip(p: AmbientPed, dir: Vector3, source: Vector3) -> bool:
	var cop := p.is_in_group("qc_police")
	if not ShotTuning.on or p.state in [AmbientPed.DRIVER, PedImpacts.KNOCKED, PedImpacts.DODGE] or cop and _seated(p) \
			or AmbientAnimals.of_ped(p) or not CombatClips.ready(SHOT_CLIP_SET):
		return false   # (an officer in his car's seat too)
	var l := p.global_basis.inverse() * dir
	var side := ("front" if l.z > 0.0 else "back") if absf(l.z) >= absf(l.x) else ("right" if l.x < 0.0 else "left")
	var clip := "non_melee_damage_" + side
	if p.clip.get_file() in ["walk", "run"] and CombatClips.has_clip(SHOT_CLIP_SET, "non_melee_damage_walk_" + side):
		clip = "non_melee_damage_walk_" + side
	if not CombatClips.has_clip(SHOT_CLIP_SET, clip):
		return false
	var pc: PedCombat = PedCombat.of(self) if PedCombat.exists() else null
	if cop:
		# (12-25: an officer out of the ragdolls' range showed nothing: PoliceDispatch lets the clip play out)
		if pc != null and pc.is_writhing(p) or not CombatClips.play(p, SHOT_CLIP_SET, clip, 0.125, true):
			return false
		p.set_meta("shot_until_ms", Time.get_ticks_msec() + int(p.clip_length() * 1000.0))
		return true
	if pc != null and (pc.is_fighting(p) or pc.is_writhing(p)):
		pc.stagger(p, SHOT_CLIP_SET, clip)
		return true
	var pop := _pop()
	if p.scenario_index >= 0 and pop != null:
		pop._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.detach_prop()
	if not CombatClips.play(p, SHOT_CLIP_SET, clip, 0.125, true):
		return false
	p.state = REACT
	active[p] = {"task": Task.STAGGER, "source": source, "t": 0.0, "aim_t": 0.0, "phase": "", "prev": -1, "shot": true}
	return true

static func _seated(p: Node) -> bool:
	var n := p.get_parent()
	while n != null and not n is GtaVehicle:
		n = n.get_parent()
	return n != null

func _cower_step(p: AmbientPed, a: Dictionary, delta: float) -> void:
	var kind := "stand" if int(a["task"]) == Task.COWER_STAND else "crouch"
	match str(a["phase"]):
		"enter":
			if p.player.current_animation_position >= p.clip_length() - 0.1:
				_play_cower(p, kind, "base")
				a["phase"] = "base"
		"base":
			var done := false
			if int(a["task"]) == Task.COWER:
				done = float(a["t"]) > EXPLOSION_COWER_S
			else:
				a["aim_t"] = float(a["aim_t"]) + delta
				done = float(a["aim_t"]) > AIM_RELEASE_S
			if done:
				_play_cower(p, kind, "exit_flee")
				a["phase"] = "exit"
		"exit":
			if p.player.current_animation_position >= p.clip_length() - 0.15:
				_flee_begin(p)
	# face the source while cowering
	var d: Vector3 = a["source"] - p.global_position
	p.rotation.y = lerp_angle(p.rotation.y, atan2(-d.x, -d.z), clampf(delta * 4.0, 0.0, 1.0))

func _flee_step(p: AmbientPed, a: Dictionary, pop: PedPopulation, delta: float) -> void:
	var src: Vector3 = a["source"]
	var speed := p.speed_of("loco:%s/run" % p.movement_dict)
	if PedCombat.exists() and PedCombat.injured_move(p, true):
		speed = PedCombat.injured_speed(true)
	if speed < 1.0:
		speed = 3.5
	var away := _away_dir(p, a)
	var dir := away
	if pop != null and p.node_next >= 0:
		var target := pop.data.walk_pos[p.node_next]
		# its own lateral line along the segment (as the wanderers' offsets: never all on the node itself)
		if p.node_cur >= 0 and p.node_cur != p.node_next:
			var seg := target - pop.data.walk_pos[p.node_cur]
			seg.y = 0.0
			if seg.length() > 0.1:
				target += seg.normalized().cross(Vector3.UP) * clampf(p.lateral, -pop.data.walk_ext[p.node_next], pop.data.walk_ext[p.node_next])
		var flat := Vector3(target.x - p.global_position.x, 0.0, target.z - p.global_position.z)
		if flat.length() < 0.9:
			var nxt := _away_node(pop, p.node_next, p.node_cur, src)
			p.node_prev = p.node_cur
			p.node_cur = p.node_next
			if nxt == p.node_cur:
				p.node_next = -1   # a local maximum: off the network, straight along its line
				a["rejoin_t"] = FLEE_REJOIN_S
			else:
				p.node_next = nxt
		elif flat.length() > 0.01:
			dir = flat.normalized()
	elif pop != null:
		a["rejoin_t"] = float(a.get("rejoin_t", 0.0)) - delta
		if float(a["rejoin_t"]) <= 0.0:
			a["rejoin_t"] = FLEE_REJOIN_S
			var n := _node_ahead(pop, p, away, 15.0, p.global_position.distance_to(src) + 3.0, src)
			if n >= 0:
				p.node_prev = -1
				p.node_cur = n
				p.node_next = n
	# apart from the other peds (the wanderers' separation, a little wider at a run)
	if pop != null:
		# (the population's positions cached this frame: Node3D.global_position recomputes the transform)
		var here := p.global_position
		var push := Vector3.ZERO
		var pos: PackedVector3Array = pop._pos
		var n := mini(pos.size(), pop.peds.size())
		for k in n:
			var q := pop.peds[k]
			if q == p or q.state == AmbientPed.DRIVER:
				continue
			var r := here - pos[k]
			r.y = 0.0
			var l := r.length()
			if l < FLEE_SEP_M and l > 0.001:
				push += r / l * (FLEE_SEP_M - l)
		dir += push * 2.0
	dir.y = 0.0
	if dir.length() > 0.01:
		dir = dir.normalized()
		p.rotation.y = lerp_angle(p.rotation.y, atan2(-dir.x, -dir.z), clampf(delta * 6.0, 0.0, 1.0))
	p.global_position += -p.global_basis.z * speed * delta
	if pop != null:
		pop._snap_height(p)   # (off the walk network: the collision floor, PedPopulation.OFF_NODE_M)
	if p.global_position.distance_to(src) > FLEE_SAFE_M or float(a["t"]) > FLEE_MAX_S:
		# back to the population: its walk-away state ends at once and rejoins the walk network
		active.erase(p)
		p.state = AmbientPed.AWAY
		p.state_t = 5.1
		p.away_dir = -p.global_basis.z
		p.play("loco", "", "walk", 0.4)
