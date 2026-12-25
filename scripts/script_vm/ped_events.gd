extends RefCounted
## Ped events and the responses the game's data gives them (gamedata/ai/event_responses.json, from
## events.meta and peds.ymt: converter gta5/eventresponse.py).
##
## The host raises an event on a script ped when the player knocks into it, attacks within melee
## reach, or fires past it. The ped's decision maker (its model's DecisionMakerName, else DEFAULT,
## with the parent chain) picks the first decision for the event that is valid on foot / in a vehicle
## and whose chance for a player source wins the roll. A head track is only a look (it never
## interrupts a task). Any other response makes the ped's running script task dormant
## (GET_SCRIPT_TASK_STATUS 2: its sequence, route, walk or clip is paused) for the response's
## duration, then the task resumes where it was.
##
## A shove is physical as well: the ped stumbles (IS_PED_RAGDOLL true, its task dormant) for
## STUMBLE_SECONDS whatever its event blocking, as the game's shove reaction does. Peds blocking
## non-temporary events (SET_BLOCKING_OF_NON_TEMPORARY_EVENTS) take no decision-maker response, as
## in the game. The response tasks run in code with clips the code picks, so the durations below are the
## host's; the reaction clips themselves are a gap until the response clip sets are exported.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const DATA := "res://gamedata/ai/event_responses.json"
const EV_KNOCKED := "EVENT_SHOCKING_PED_KNOCKED_INTO_BY_PLAYER"
const EV_MELEE := "EVENT_MELEE_ACTION"
const EV_WHIZZED := "EVENT_SHOT_FIRED_WHIZZED_BY"
const EV_DAMAGE := "EVENT_DAMAGE"
const KNOCK_DIST := 0.6      ## m between the player and the ped's root (horizontal): a shove
const KNOCK_SPEED := 0.4     ## m/s the player must be moving to knock into a ped
const MELEE_DIST := 1.6      ## m: an attack within this reaches the ped
const WHIZZ_DIST := 2.0      ## m of a fired shot's line past the ped
const COOLDOWN := 3.0        ## s before the same ped reacts to the same event again
const STUMBLE_SECONDS := 1.2 ## a shoved ped's stumble (host value: the game runs a physics reaction)
const ATTACK := 24           ## INPUT_ATTACK
const MELEE_LIGHT := 140     ## INPUT_MELEE_ATTACK_LIGHT
const WEAPON_UNARMED := 0xA2719263
## Seconds a response keeps the script task dormant (host values; the game's response tasks end on
## their own conditions).
const DURATION := {
	"RESPONSE_TASK_SHOCKING_EVENT_HURRY_AWAY": 4.0, "RESPONSE_TASK_THREAT": 4.0, "RESPONSE_TASK_AGITATED": 5.0,
	"RESPONSE_TASK_TURN_TO_FACE": 1.5, "RESPONSE_TASK_EVASIVE_STEP": 1.2, "RESPONSE_TASK_COMBAT": 8.0,
	"RESPONSE_TASK_FLEE": 8.0, "RESPONSE_TASK_COWER": 6.0, "RESPONSE_TASK_HANDS_UP": 6.0,
	"RESPONSE_TASK_SHOCKING_EVENT_WATCH": 5.0, "RESPONSE_TASK_CROUCH": 3.0,
}
const DEFAULT_DURATION := 3.0

static var _data: Dictionary = {}
static var _loaded := false
static var _rng := RandomNumberGenerator.new()
static var _last_player := Vector3.INF

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	_rng.seed = 7
	if FileAccess.file_exists(DATA):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(DATA))
		if d is Dictionary:
			_data = d

static func available() -> bool:
	_ensure()
	return not _data.is_empty()

## The response task a ped of this model takes to an event from the player ("" for none).
static func response_task(model: String, event: String, in_vehicle: bool, dist_sq: float) -> String:
	_ensure()
	var dm: String = _data.get("ped_decision_makers", {}).get(model.to_lower(), "DEFAULT")
	var dms: Dictionary = _data.get("decision_makers", {})
	var seen := {}
	while dm != "" and dms.has(dm) and not seen.has(dm):
		seen[dm] = true
		for rn in dms[dm].get("responses", []):
			var r: Dictionary = _data.get("responses", {}).get(rn, {})
			if r.get("event", "") != event:
				continue
			for d in r.get("decisions", []):
				var flags: Array = d.get("flags", [])
				if not (("ValidInCar" in flags) if in_vehicle else ("ValidOnFoot" in flags)):
					continue
				var mn: float = d.get("distance_min_sq", -1.0)
				var mx: float = d.get("distance_max_sq", -1.0)
				if (mn >= 0.0 and dist_sq < mn) or (mx >= 0.0 and dist_sq > mx):
					continue
				var c: float = d.get("chance_player", 0.0)
				if c <= 0.0 or (c < 1.0 and _rng.randf() >= c):
					continue
				return str(d.get("task", ""))
			return ""  # the first response for the event decides
		dm = str(dms[dm].get("parent", ""))
	return ""

## Raises an event on a ped from the player: the response puts its task dormant (see the file header).
static func raise(host, h: int, event: String) -> String:
	var st: Dictionary = host.entity_state(h)
	if h == host.player_handle() or host.entity(h) == null or not host.is_ped(h):
		return ""
	if st.get("SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", false):
		return ""
	var cool: Dictionary = st.get_or_add("event_cool", {})
	if float(cool.get(event, 0.0)) > 0.0:
		return ""
	cool[event] = COOLDOWN
	if not available():
		host.gap("event responses", "gamedata/ai/event_responses.json")
		return ""
	var a: Vector3 = NativesWorld.gpos(host.entity(h))
	var pn: Node3D = host.entity(host.player_handle())
	var d2: float = a.distance_squared_to(NativesWorld.gpos(pn)) if pn != null else 0.0
	var task := response_task(host.model_name(host.entity_model(h)), event, host.ped_vehicle(h) != 0, d2)
	if task == "" or task == "RESPONSE_TASK_HEAD_TRACK":
		return task
	st["reaction"] = {"task": task, "event": event, "left": float(DURATION.get(task, DEFAULT_DURATION))}
	host.gap("reaction clip", task.to_lower())
	return task

static func reacting(st: Dictionary) -> bool:
	return st.has("reaction") or float(st.get("ragdoll", 0.0)) > 0.0 or st.has("body")   # ("body": script_ped_body.gd)

## A shove: the ped stumbles, then (unless it blocks events) responds to being knocked into.
static func shove(host, h: int) -> void:
	var st: Dictionary = host.entity_state(h)
	if float(st.get("event_cool", {}).get(EV_KNOCKED, 0.0)) > 0.0:
		return
	st["ragdoll"] = STUMBLE_SECONDS
	raise(host, h, EV_KNOCKED)
	st.get_or_add("event_cool", {})[EV_KNOCKED] = COOLDOWN

## Per frame (before the tasks advance): detects the player's shoves, attacks and shots near script
## peds, and runs reactions down.
static func advance(host, delta: float) -> void:
	var lead: int = host.player_handle()
	var pn: Node3D = host.entity(lead)
	var p: Vector3 = NativesWorld.gpos(pn) if pn != null else Vector3.INF
	var speed := 0.0
	if pn != null and _last_player != Vector3.INF and delta > 0.0:
		speed = Vector2(p.x - _last_player.x, p.z - _last_player.z).length() / delta
	_last_player = p
	var attack: bool = host.control_state(ATTACK, 1) or host.control_state(MELEE_LIGHT, 1)
	var w: int = int(host.entity_state(lead).get("weapon", 0)) & 0xFFFFFFFF
	var armed: bool = w != 0 and w != WEAPON_UNARMED
	var ray: Array = host.aim_ray() if attack and armed else []
	for h in host.active_handles():
		if not host._state.has(h):
			continue
		var st: Dictionary = host._state[h]
		var cool: Dictionary = st.get("event_cool", {})
		for e in cool.keys():
			cool[e] = float(cool[e]) - delta
		if st.has("ragdoll"):
			st.ragdoll = float(st.ragdoll) - delta
			if st.ragdoll <= 0.0:
				st.erase("ragdoll")
		if st.has("reaction"):
			st.reaction.left -= delta
			if st.reaction.left <= 0.0:
				st.erase("reaction")
		if h == lead or pn == null or not host.is_ped(h) or st.has("death"):
			continue
		var n: Node3D = host.entity(h)
		if n == null:
			continue
		var q := NativesWorld.gpos(n)
		var flat := Vector2(q.x - p.x, q.z - p.z).length()
		if flat < KNOCK_DIST and speed > KNOCK_SPEED and host.ped_vehicle(lead) == 0:
			shove(host, h)
		if attack and not armed and flat < MELEE_DIST:
			raise(host, h, EV_MELEE)
		if not ray.is_empty():
			var o: Vector3 = ray[0]
			var dir: Vector3 = (ray[1] as Vector3).normalized()
			var c := q + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0)
			var t := (c - o).dot(dir)
			if t > 0.0 and (o + dir * t).distance_to(c) < WHIZZ_DIST:
				raise(host, h, EV_WHIZZED)
