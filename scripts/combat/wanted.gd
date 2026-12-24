class_name Wanted
extends Node
## The player's wanted level (combat e) with the game's rules where its files give them
## (converter/wanted_data.py -> gamedata/weapons/wanted.json: dispatch.meta, crimeinformation.meta):
##   stars        wanted points against WantedLevelThresholds (0 / 50 / 180 / 550 / 1200 / 3800); the level only
##                rises while wanted
##   witnesses    crimeinformation.meta WitnessInformation: Flags MustBeWitnessed -> someone must see it (or hear it
##                within MaxDistanceToHear); AdditionalFlagsForSP MustNotifyLawEnforcement -> a civilian witness
##                phones it in after CALL_DELAY_S (and must live that long), a police witness reports at once;
##                crimes with no witness flags count at once
##   evasion      while no police officer sees the player (in ImmediateDetectionRange, or within COP_SIGHT_M with
##                line of sight) the stars flash (HUD_WANTED_STARS FLASH_WANTED_STARS with the level's
##                HiddenEvasionTimes) and once hidden that long the wanted level clears; being seen again stops it
##   search area  SingleplayerWantedLevelRadius around the last seen position (the dispatch side uses it)
## The points each crime is worth are in the game's code, not its files: CRIME_POINTS is INFERRED (FORMATS.md).
## Police officers are the nodes in group "qc_police" (dispatch: combat e2).

signal level_changed(level: int)
signal crime_reported(crime: String, pos: Vector3)

const PATH := "res://gamedata/weapons/wanted.json"
## INFERRED: wanted points per crime (the thresholds are the data's)
const CRIME_POINTS := {"CRIME_FIREARM_DISCHARGE": 50, "CRIME_SHOOT_PED": 50, "CRIME_SHOOT_NONLETHAL_PED": 50,
	"CRIME_SHOOT_PED_SUPPRESSED": 50, "CRIME_HIT_PED": 20, "CRIME_STAB_PED": 50, "CRIME_KILL_PED": 80,
	"CRIME_STEALTH_KILL_PED": 80, "CRIME_CAUSE_EXPLOSION": 80, "CRIME_MOLOTOV": 80, "CRIME_TARGET_COP": 50,
	"CRIME_SHOOT_AT_COP": 180, "CRIME_SHOOT_NONLETHAL_COP": 180, "CRIME_SHOOT_COP": 180, "CRIME_HIT_COP": 50,
	"CRIME_STAB_COP": 180, "CRIME_KILL_COP": 550, "CRIME_STEALTH_KILL_COP": 550, "CRIME_STEAL_CAR": 50,
	"CRIME_STEAL_VEHICLE": 50,
	# world physics round (scripts/physics/ped_impacts.gd): a ped / an officer hit by the player's car (as hitting one)
	"CRIME_RUNOVER_PED": 20, "CRIME_RUNOVER_COP": 50}
const WITNESS_SIGHT_M := 40.0   ## INFERRED: how far a civilian sees a crime
const COP_SIGHT_M := 60.0       ## INFERRED: how far an officer sees the player / a crime
const CALL_DELAY_S := 5.0       ## INFERRED: a civilian's phone call to the police
const SEEN_CHECK_S := 0.25
const EYE := 1.6

static var _doc: Dictionary = {}
static var current: Wanted

## Reports a crime to the player's wanted level when there is one (the combat code's single entry point).
static func report(name: String, pos: Vector3, victim: Node3D = null) -> void:
	if current != null and is_instance_valid(current):
		current.crime(name, pos, victim)

## A police officer: in group "qc_police", or one of the game's police models.
static func is_cop(n: Node) -> bool:
	if n == null:
		return false
	if n.is_in_group("qc_police"):
		return true
	var m := str(n.get("model")) if "model" in n else ""
	return m.begins_with("s_m_y_cop") or m.begins_with("s_f_y_cop") or m.begins_with("s_m_y_sheriff") 		or m.begins_with("s_f_y_sheriff") or m.begins_with("s_m_y_swat") or m.begins_with("s_m_y_hwaycop")

## The player's gun pointing at an officer (CRIME_TARGET_COP), checked by the weapons a few times a second.
func aim_check(from: Vector3, dir: Vector3) -> void:
	for c in get_tree().get_nodes_in_group("qc_police"):
		if c is Node3D and not (c as Node).get_meta("qc_dead", false):
			var v := (c as Node3D).global_position + Vector3.UP * 1.1 - from
			# counts while not wanted only (INFERRED: once wanted, aiming at the police adds nothing)
			if level == 0 and v.length() < 40.0 and v.normalized().dot(dir.normalized()) > cos(deg_to_rad(4.0)):
				crime("CRIME_TARGET_COP", from)
				return

func _ready() -> void:
	current = self
	# test hook: `--wanted=<n>` (command line or questcity_args.txt) holds that level, re-set 30 s after it clears
	for a in OS.get_cmdline_user_args() + (load("res://scripts/world/quest_world.gd").extra_args() as PackedStringArray):
		if a.begins_with("--wanted="):
			var n := int(a.trim_prefix("--wanted="))
			var t := Timer.new()
			t.wait_time = 30.0
			t.timeout.connect(func() -> void:
				if level == 0:
					print("[wanted] test hook: level %d" % n)
					set_level(n))
			add_child(t)
			t.start()
var player: Node3D
var hud: WeaponHud
var points := 0
var level := 0
var last_seen := Vector3.ZERO
var seen := true
var hidden_t := 0.0
var _check_t := 0.0
var _calls: Array = []          ## [[seconds left, witness node, crime, pos]]
var _recent: Dictionary = {}    ## crime -> seconds until it may count again (rapid fire counts once a second)

static func data() -> Dictionary:
	if _doc.is_empty() and FileAccess.file_exists(PATH):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		if d is Dictionary:
			_doc = d
	return _doc

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

static func dispatch(key: String) -> Variant:
	return (data().get("dispatch", {}) as Dictionary).get(key)

func threshold(l: int) -> int:
	var t: Array = dispatch("WantedLevelThresholds") if dispatch("WantedLevelThresholds") is Array else [0, 50, 180, 550, 1200, 3800]
	return int(t[clampi(l, 0, t.size() - 1)])

func evasion_ms(l: int) -> int:
	var t: Variant = dispatch("HiddenEvasionTimes")
	return int((t as Array)[clampi(l, 0, (t as Array).size() - 1)]) if t is Array else 30000

func search_radius(l: int) -> float:
	var t: Variant = dispatch("SingleplayerWantedLevelRadius")
	return float((t as Array)[clampi(l, 0, (t as Array).size() - 1)]) if t is Array else 0.0

## Sets the level directly (the scripts' SET_PLAYER_WANTED_LEVEL; 0 clears).
func set_level(l: int) -> void:
	l = clampi(l, 0, 5)
	points = threshold(l) if l > 0 else 0
	_apply(l)

func _apply(l: int) -> void:
	if l == level:
		return
	level = l
	seen = true
	hidden_t = 0.0
	if player != null:
		last_seen = player.global_position
	if hud != null:
		hud.set_wanted(level)
	level_changed.emit(level)

# -- crimes ---------------------------------------------------------------------------------------------------------

## A crime by the player at `pos`. `victim`: the ped it was done to (a victim who survives can report it).
func crime(name: String, pos: Vector3, victim: Node3D = null) -> void:
	if not CRIME_POINTS.has(name) or float(_recent.get(name, 0.0)) > 0.0:
		return
	_recent[name] = 1.0
	var wi: Dictionary = (data().get("crimes", {}).get(name, {}) as Dictionary).get("WitnessInformation", {})
	var flags := str(wi.get("Flags", ""))
	var sp_flags := str(wi.get("AdditionalFlagsForSP", ""))
	if not "MustBeWitnessed" in flags:
		_report(name, pos)
		return
	var hear := float(wi.get("MaxDistanceToHear", 0.0))
	# a police officer who sees or hears it reports at once
	for c in get_tree().get_nodes_in_group("qc_police"):
		if c is Node3D and _perceives(c as Node3D, pos, COP_SIGHT_M, hear):
			_report(name, pos)
			return
	if level > 0 and not "MustNotifyLawEnforcement" in sp_flags:
		_report(name, pos)   # already wanted: any witnessed crime adds (INFERRED)
		return
	var witnesses := _civilians()
	if "OnlyVictimCanNotifyLawEnforcement" in sp_flags:
		witnesses = [victim] if victim != null else []
	for p in witnesses:
		if p == victim or _perceives(p, pos, WITNESS_SIGHT_M, hear):
			if "MustNotifyLawEnforcement" in sp_flags:
				_calls.append([CALL_DELAY_S, p, name, pos])
			else:
				_report(name, pos)
			return

## The scripts' SET_MAX_WANTED_LEVEL and SET_POLICE_IGNORE_PLAYER (ScriptHost natives_combat): crimes raise the level up to
## max_level only, and none while the police ignore the player.
var max_level := 5
var police_ignore := false

func _report(name: String, pos: Vector3) -> void:
	if police_ignore:
		return
	points += int(CRIME_POINTS[name])
	var l := level
	while l < max_level and points >= threshold(l + 1):
		l += 1
	crime_reported.emit(name, pos)
	if l > level:
		_apply(l)
	elif level > 0:
		_saw()

func _civilians() -> Array:
	var out: Array = []
	var pop := get_tree().root.find_child("Peds", true, false)
	if pop is PedPopulation:
		for p in (pop as PedPopulation).peds:
			if is_instance_valid(p) and not p.get_meta("qc_dead", false) and not p.model.begins_with("a_c_"):
				out.append(p)
	return out

## Whether `who` sees `pos` (within `sight` and in line of sight) or hears it (within `hear`).
func _perceives(who: Node3D, pos: Vector3, sight: float, hear: float) -> bool:
	if not is_instance_valid(who) or who.get_meta("qc_dead", false):
		return false
	var eye := who.global_position + Vector3.UP * EYE
	var d := eye.distance_to(pos)
	if hear > 0.0 and d <= hear:
		return true
	if d > sight:
		return false
	return _los(eye, pos + Vector3.UP * 0.5)

func _los(a: Vector3, b: Vector3) -> bool:
	var q := PhysicsRayQueryParameters3D.create(a, b)
	if player is CollisionObject3D:
		q.exclude = [(player as CollisionObject3D).get_rid()]
	# (glass round 11-03: seen through glass but GLASS_OPAQUE: WorldGlass)
	return WorldGlass.ray(player.get_world_3d().direct_space_state, q, true).is_empty()

# -- evasion --------------------------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	for k in _recent.keys():
		_recent[k] = float(_recent[k]) - delta
	for c in _calls.duplicate():
		c[0] = float(c[0]) - delta
		if float(c[0]) <= 0.0:
			_calls.erase(c)
			if is_instance_valid(c[1]) and not (c[1] as Node).get_meta("qc_dead", false):
				_report(str(c[2]), c[3])
	if level == 0 or player == null:
		if _radar_node != null:
			_radar_flash(false)
		return
	_radar_flash(seen)
	_check_t -= delta
	if _check_t <= 0.0:
		_check_t = SEEN_CHECK_S
		var now_seen := _police_sees_player()
		if now_seen:
			_saw()
		elif seen:
			seen = false
			hidden_t = 0.0
			if hud != null:
				hud.flash_wanted(evasion_ms(level))
	if not seen:
		hidden_t += delta
		if hidden_t * 1000.0 >= evasion_ms(level):
			points = 0
			if hud != null:
				hud.stop_flash_wanted()
			_apply(0)

## The radar's wanted flash (GfxRadar.wanted_flash): on while the police see a wanted player.
var _radar_node: Node = null
var _radar_look_ms := -100000
func _radar_flash(on: bool) -> void:
	if not is_inside_tree():
		return
	if (_radar_node == null or not is_instance_valid(_radar_node)) and Time.get_ticks_msec() - _radar_look_ms > 2000:
		_radar_look_ms = Time.get_ticks_msec()
		_radar_node = null
		for n in get_tree().root.find_children("*", "Node2D", true, false):
			if n is GfxRadar:
				_radar_node = n
				break
	if _radar_node != null and is_instance_valid(_radar_node):
		_radar_node.set("wanted_flash", on)

func _saw() -> void:
	if player != null:
		last_seen = player.global_position
	if not seen:
		seen = true
		hidden_t = 0.0
		if hud != null:
			hud.stop_flash_wanted()
			hud.set_wanted(level)

func _police_sees_player() -> bool:
	var imm := float(dispatch("ImmediateDetectionRange") if dispatch("ImmediateDetectionRange") != null else 25.0)
	var p := player.global_position + Vector3.UP * 1.0
	for c in get_tree().get_nodes_in_group("qc_police"):
		if not (c is Node3D) or (c as Node).get_meta("qc_dead", false):
			continue
		var d := (c as Node3D).global_position.distance_to(player.global_position)
		if d <= imm:
			return true
		if d <= COP_SIGHT_M and _los((c as Node3D).global_position + Vector3.UP * EYE, p):
			return true
	return false
