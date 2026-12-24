class_name GtaFootsteps
extends Node
## Footsteps of the player and the nearest peds from the game's data: each step plays the
## shoe's ShoeAudioSettings sound (walk / run; wet_walk / wet_run while the ground is wet) and
## the surface's footstep SoundSet sound (CollisionMaterialSettings "walk" / "run") of the
## material under the foot (GtaSurfaces); a landing after a fall plays both "land" sounds.
## Cadence (INFERRED, no animation tags on our side): one step per STEP_WALK m at walking
## speed, per STEP_RUN m running (> RUN_SPEED m/s); sprinting uses the run sounds.
## Shoes (INFERRED, the ped's clothing audio ids are not read): Michael shoe_dress_shoes,
## Franklin shoe_trainers, Trevor shoe_heavy_boots; peds shoe_trainers, female peds shoe_heels.

const Voice := preload("res://scripts/audio/sound_voice.gd")
const Surfaces := preload("res://scripts/audio/surfaces.gd")
const STEP_WALK := 0.75
const STEP_RUN := 1.25
const RUN_SPEED := 2.6
const MIN_SPEED := 0.4
const PED_RANGE := 18.0
## FITTED (capture 2026-10-13, aud_walk_pier_wood, the one row whose steps stand clear of the bed:
## the game's steps -40.1 dB (6.5 dB over the pier's bed), ours -45.1 dB alone, i.e. ~4 dB under).
## The cadence (one step per 0.75 m at 1.5 m/s = 0.50 s) matched the game's (0.485 s median on
## the same row), so it stays.
const TRIM_DB := 4.0
const FOOT_SPREAD := 0.12        ## INFERRED: half the stance width (m)
const MAX_PEDS := 4
const FALL_SPEED := 2.5          ## m/s, INFERRED: the downward speed that makes a drop a fall (not stairs or a slope)
const MAX_FALL_STEP := 1.5       ## m in one frame: more is a teleport or a ground snap, not a fall
const CHAR_SHOES := {"michael": "shoe_dress_shoes", "franklin": "shoe_trainers", "trevor": "shoe_heavy_boots"}

var player: Node3D = null            ## the on-foot player (its feet: global_position)
var character := "michael"
var wetness := 0.0                   ## 0..1 (QuestWorld.weather.wetness)
var peds: Array = []                 ## Node3D peds to step for (GtaAudio fills it)
var steps := 0
var _sounds: Dictionary = {}
var _shoes: Dictionary = {}
var _track: Dictionary = {}          ## node -> {pos, dist, air}
var _rng := RandomNumberGenerator.new()
var _frame := 0

func _ready() -> void:
	_sounds = Voice.table("world_sounds.json")
	var w := Voice.table("world_audio.json")
	_shoes = w.get("shoes", {})
	_rng.randomize()

static func godot_to_gta(p: Vector3) -> Vector3:
	return Vector3(p.x, -p.z, p.y)

func _process(delta: float) -> void:
	if delta <= 0.0:
		return
	_frame += 1
	if _frame % 600 == 0:   # walkers freed or not stepped for a while
		for k in _track.keys():
			if not is_instance_valid(k) or int((_track[k] as Dictionary).get("frame", 0)) < _frame - 2:
				_track.erase(k)
	if player != null and is_instance_valid(player) and player.get("seated") != true:
		_walker(player, CHAR_SHOES.get(character, "shoe_trainers"), delta, true)
	var n := 0
	for p in peds:
		if n >= MAX_PEDS or not is_instance_valid(p):
			continue
		n += 1
		_walker(p, "shoe_heels" if p.get("female") == true else "shoe_trainers", delta, false)

## Steps for one walker from its horizontal travel since the last frame.
func _walker(node: Node3D, shoe: String, delta: float, is_player: bool) -> void:
	var pos := node.global_position
	var s: Dictionary = _track.get(node, {})
	# a walker not stepped last frame (a ped back among the nearest MAX_PEDS after a while, a pooled ped moved to
	# its next spot) starts over: its old position is not a fall (gameplay fixes 10-25: the peds' "land" sounds,
	# melee__0b765e08 / 72dd70a5_*, played several times a second on drives with no fall)
	if s.is_empty() or int(s.get("frame", -10)) != _frame - 1:
		_track[node] = {"pos": pos, "dist": 0.0, "fall": 0.0, "hold": 0, "frame": _frame}
		return
	s["frame"] = _frame
	var d: Vector3 = pos - (s["pos"] as Vector3)
	s["pos"] = pos
	var flat := Vector2(d.x, d.z).length()
	var speed := flat / delta
	if flat > 0.001:
		s["dir"] = Vector3(d.x, 0.0, d.z).normalized()
	if flat > 3.0 or absf(d.y) > MAX_FALL_STEP:   # teleported / fast travel / respawned / snapped to the ground
		s["dist"] = 0.0
		s["fall"] = 0.0
		return
	# a fall of more than 1 m (stairs, kerbs and slopes are smaller and slower): a landing when it stops. Only a
	# drop faster than FALL_SPEED counts (a body falling free passes it in ~0.25 s; walking down stairs or a ped
	# carried down a steep street does not); a frame or two without motion inside a fall (physics / clock ticks)
	# keeps it
	if d.y < 0.0 and -d.y / delta > FALL_SPEED:
		s["fall"] = float(s["fall"]) - d.y
		s["hold"] = 0
	elif float(s["fall"]) > 0.0 and d.length_squared() < 1e-10 and int(s["hold"]) < 2:
		s["hold"] = int(s["hold"]) + 1
	elif float(s["fall"]) > 1.0:
		_step(node, shoe, "land", is_player)
		s["fall"] = 0.0
	else:
		s["fall"] = 0.0
	# speed over the last ~0.25 s (frames can carry no motion between physics / clock ticks)
	s["avg"] = lerpf(float(s.get("avg", 0.0)), speed, clampf(delta * 4.0, 0.0, 1.0))
	var sp: float = s["avg"]
	if sp < MIN_SPEED:
		s["dist"] = 0.0   # standing: the next step starts a new walk
		return
	s["dist"] = float(s["dist"]) + flat
	var run := sp > RUN_SPEED
	if float(s["dist"]) >= (STEP_RUN if run else STEP_WALK):
		s["dist"] = 0.0
		_step(node, shoe, "run" if run else "walk", is_player)

func _step(node: Node3D, shoe: String, gait: String, is_player: bool) -> void:
	steps += 1
	var feet := node.global_position
	var mat: Dictionary = Surfaces.at(godot_to_gta(feet))
	var sh: Dictionary = _shoes.get(shoe, {})
	var slot := gait
	if wetness > 0.3 and gait != "land" and not str(sh.get("wet_" + gait, "")).is_empty():
		slot = "wet_" + gait
	var where: Variant = feet if not is_player else feet + Vector3(0, 0.05, 0)
	# left and right foot in turn, FOOT_SPREAD m either side of the walker's line (the steps are
	# not all dead centre: the capture's steps are stereo, correlation 0.78-0.80)
	var tr: Dictionary = _track.get(node, {})
	var side := 1.0 if bool(tr.get("left", false)) else -1.0
	tr["left"] = not bool(tr.get("left", false))
	var dir: Vector3 = tr.get("dir", Vector3.FORWARD)
	where = (where as Vector3) + Vector3(-dir.z, 0.0, dir.x).normalized() * FOOT_SPREAD * side
	# the shoe's own (hard sole) layer scaled by the surface's footstep scaling (CollisionMaterialSettings:
	# concrete 1, wood 0.8, sand 0.5, grass 0.2, carpet 0; INFERRED reading of the field), so soft ground is
	# heard through its own material set
	var shoe_db := TRIM_DB + linear_to_db(maxf(float(mat.get("footstep_scaling", 1.0)), 0.03))
	var ps: Array = Voice.play(_sounds, str(sh.get(slot, "")), self, where, false, shoe_db, 2.0, _rng)
	var fs: Dictionary = mat.get("footstep_set", {})
	ps.append_array(Voice.play(_sounds, str(fs.get(gait, "")), self, where, false, TRIM_DB, 2.0, _rng))
	# (the Haas widening used on engines decorrelated steps to 0.05 against the game's 0.78-0.80: not used)
