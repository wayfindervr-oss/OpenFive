class_name ShotTuning
extends RefCounted
## The numbers of the shot reactions (ShotReact), in one place, each with where it comes from:
##   GAME      the tuning of the player's own game, read by the converter (converter/shot_tuning.py ->
##             gamedata/weapons/shot_tuning.json) and loaded here; none of those numbers is in this file
##   MEASURED  measured on the exported ped, clip or ragdoll, or in the running game (`real`)
##   INFERRED  the meaning or unit is read from the data's names, the use of it here is ours
##   CHOSEN    ours, by eye and by test_shot_react
## The controllers the game feeds its numbers to are NaturalMotion's and proprietary: none of their code is used or
## reproduced here. ShotReact is our own balance / stagger / fall controller.
## QC_OLD_SHOT_REACT=1: none of it (the reactions before the round). QC_SHOT_TUNE=<file>: that file (tests; "none": ours only).

static var on := OS.get_environment("QC_OLD_SHOT_REACT") != "1"

const PATH := "res://gamedata/weapons/shot_tuning.json"

## The weapon sets (GAME), picked by the weapon's group. What the file does not give is the normal set's; without the file,
## every set is OWN_SET. Filled by ensure().
##   steps                the most steps it takes to keep its balance
##   give_up_h            the balance is lost under this share of the standing height
##   loose_fall/_stagger, arms_loose   how loose the muscles are, falling / staggering / the arms at least
##   weak0, weak_ramp     (s) no muscle, then back to full
##   reach_s              (s) until a hand goes to the wound (-1: never)
##   snap, unsnap, unsnap_s   the back's jolt, the share of it that comes back, and when (s)
##   spin                 the turn a hit gives (0: none; its unit is the game's solver's: a ratio here)
##   per_shot, recover    each round's force is less by this share; what comes back of it (1/s)
static var SETS := {}
## CHOSEN  a plain set of our own, for a build whose data has no shot_tuning.json
const OWN_SET := {"steps": 3, "give_up_h": 0.6, "loose_fall": 0.6, "loose_stagger": 0.45, "arms_loose": 0.2, "weak0": 0.08, "weak_ramp": 0.25,
	"reach_s": 0.45, "snap": 1.1, "unsnap": 0.35, "unsnap_s": 0.06, "spin": 0.0, "per_shot": 0.15, "recover": 1.0}
## CHOSEN  where the reactions met the real game's measurements with a value of ours in place of the game's
const OVER := {
	"automatic": {"arms_loose": 0.1},
	"shotgun": {"arms_loose": 0.1, "per_shot": 0.0, "recover": 2.0},
	"sniper": {"arms_loose": 0.1, "loose_stagger": 0.4, "unsnap": 0.3, "unsnap_s": 0.05},
}
const GROUP_SET := {"GROUP_PISTOL": "normal", "GROUP_SMG": "smg", "GROUP_RIFLE": "automatic", "GROUP_MG": "automatic",
	"GROUP_SHOTGUN": "shotgun", "GROUP_SNIPER": "sniper", "GROUP_HEAVY": "mini"}

## A bullet's impulse (kg m/s) is the weapon's own (weapons.json force_hit_ped); for a weapon without one:
const FORCE_DEFAULT := 100.0                 ## CHOSEN
## The impulse and behaviour rules (GAME; the values here are CHOSEN ones, for a build without the file).
static var HEALTH_MULT := Vector2(1.25, 1.0) ## at no health, at full health
static var KILL_MULT := 1.5                  ## the round that kills
static var KILL_MULT_RAPID := 1.2            ## ... after RAPID_COUNT hits
static var RAPID_COUNT := 4
static var HEAD_MULT := 1.1
static var AUTO_FIRST_MULT := 1.3            ## the first round of a burst
static var IMPULSE_MAX := 450.0              ## one frame's pellets together (INFERRED: per hit there)
static var UPPER_ARM_MAX := 45.0
static var LOWER_ARM_MAX := 20.0
static var CLAVICLE_MULT := 0.75
static var RUN_AGAINST := 1.8                ## running into the bullet
static var RUN_WITH := 0.4                   ## running away from it
static var MIN_REACT_S := 0.8
static var MIN_DOWN_S := 1.8
static var LAST_STAND_S := 0.5
static var LEG_INJURY_S := 1.8
static var LEG_INJURY := 0.5
static var LEG_LIMP_BEND := 0.2
static var REACH_NECK_S := 0.05
static var REACH_LEG_S := 0.05
static var REACH_ARM := false                ## the game's peds do not hold a shot arm
static var REACH_HEAD := false
static var BACK_SNAP := 1.4                  ## hit in the back

static var _have := false

## Loads the player's own numbers, once they are there (the packs come after the first scripts).
static func ensure() -> void:
	if _have:
		return
	var env := OS.get_environment("QC_SHOT_TUNE")
	var path := env if env != "" else PATH
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	if d is Dictionary and (d as Dictionary).has("rules") and (d as Dictionary).has("sets"):
		_have = true
		_rules(d["rules"])
		_fill(d["sets"], (d["sets"] as Dictionary).get("normal", OWN_SET))
	elif SETS.is_empty():
		push_warning("[shot] no %s: the reactions run on our own numbers" % path)
		_fill({}, OWN_SET)

static func _fill(sets: Dictionary, base: Dictionary) -> void:
	for k: String in ["normal", "automatic", "smg", "mini", "shotgun", "sniper"]:
		var s := OWN_SET.duplicate()
		s.merge(base, true)
		s.merge(sets.get(k, {}), true)
		if not sets.is_empty():
			s.merge(OVER.get(k, {}), true)
		SETS[k] = s

static func _rules(g: Dictionary) -> void:
	HEALTH_MULT = Vector2(float(g.get("health_mult_min", HEALTH_MULT.x)), float(g.get("health_mult_max", HEALTH_MULT.y)))
	KILL_MULT = float(g.get("kill_mult", KILL_MULT))
	KILL_MULT_RAPID = float(g.get("kill_mult_rapid", KILL_MULT_RAPID))
	RAPID_COUNT = int(g.get("rapid_count", RAPID_COUNT))
	HEAD_MULT = float(g.get("head_mult", HEAD_MULT))
	AUTO_FIRST_MULT = float(g.get("auto_first_mult", AUTO_FIRST_MULT))
	IMPULSE_MAX = float(g.get("impulse_max", IMPULSE_MAX))
	UPPER_ARM_MAX = float(g.get("upper_arm_max", UPPER_ARM_MAX))
	LOWER_ARM_MAX = float(g.get("lower_arm_max", LOWER_ARM_MAX))
	CLAVICLE_MULT = float(g.get("clavicle_mult", CLAVICLE_MULT))
	RUN_AGAINST = float(g.get("run_against", RUN_AGAINST))
	RUN_WITH = float(g.get("run_with", RUN_WITH))
	MIN_REACT_S = float(g.get("min_react_ms", MIN_REACT_S * 1000.0)) / 1000.0
	MIN_DOWN_S = float(g.get("min_down_ms", MIN_DOWN_S * 1000.0)) / 1000.0
	LAST_STAND_S = float(g.get("last_stand_s", LAST_STAND_S))
	LEG_INJURY_S = float(g.get("leg_injury_s", LEG_INJURY_S))
	LEG_INJURY = float(g.get("leg_injury", LEG_INJURY))
	LEG_LIMP_BEND = float(g.get("leg_limp_bend", LEG_LIMP_BEND))
	REACH_NECK_S = float(g.get("reach_neck_s", REACH_NECK_S))
	REACH_LEG_S = float(g.get("reach_leg_s", REACH_LEG_S))
	REACH_ARM = bool(g.get("reach_arm", REACH_ARM))
	REACH_HEAD = not bool(g.get("no_reach_head", not REACH_HEAD))
	BACK_SNAP = float(g.get("back_snap", BACK_SNAP))

# --- ours --------------------------------------------------------------------------------------------------------
## the impulse's way into the body
const HOP_FADE := 0.55          ## CHOSEN  the share a joint passes on to the next body (the struck part takes the most)
const LOCAL_SHARE := 0.62       ## CHOSEN  of the impulse that jolts the parts near the hit; the whole body takes it all in the balance
## CHOSEN to meet what is MEASURED (real, burst: the 2nd, 3rd, 4th ... round adds 1.17, 0.53, 0.40 m/s to the chest over 5 steps):
## m/s given to the part it strikes. (Round 3: 2.2, 1.2, 1.0 before, fitted while body_part took a chest hit for the hips', then
## a thigh's and a shin's; on the part that is really struck those gave 0.85, 0.22, 0.20, these 1.12, 0.44, 0.46)
const JERK_MIN := [0.0, 2.9, 2.0, 1.6]
const PUSH_V_MAX := 2.5         ## CHOSEN  m/s along the shot: a body going this fast already is pushed no further (from the 5th round on)
const LOCAL_SHARE_ARM := 1.0     ## MEASURED  real: a shot arm is 43 cm back after 0.11 s
const LOCAL_V_ARM := 5.0         ## MEASURED  ... (m/s)
const LOCAL_HEAVY := 0.6         ## MEASURED  real: a rifle's first round moves a living chest 21 cm, a pistol's 17
const SHELL_THROW := 0.6        ## CHOSEN  m/s a shotgun's lethal shell adds to the whole falling body
const LOCAL_V_MAX := 3.0        ## CHOSEN  a struck body's speed cap (m/s): the solver, and no torn look
const SNAP_W := 5.0             ## CHOSEN  rad/s the spine and neck snap by at snapMag 1 and the pistol's force
const SNAP_W_TRUNK := 2.0       ## MEASURED  real, chest / pistol: 0.3 s on, hips, chest and head are over each other (33, 36, 34 cm back)
const UPRIGHT_K := 0.5          ## CHOSEN  ... the back's hold for that
const FLING_S := 0.42           ## MEASURED  real: the hands are up in front (135 and 126 cm high) until about then
const FLING_K := 0.42           ## CHOSEN
const SNAP_W_MAX := 7.0         ## CHOSEN  rad/s, a shotgun's pellets together
const BODY_SHARE := 0.55        ## CHOSEN  of the impulse / the ped's mass that its balance takes
const BODY_V_MAX := 4.0         ## CHOSEN  (m/s) after one frame's hits
const ARM_BODY_SHARE := 0.8     ## CHOSEN  (its impulse is capped already)
const SPIN_LEVER_I := 5.0       ## CHOSEN  kg m2: the turn a hit off the middle gives (a standing ped's own 1.2, held by the feet)
const SPIN_MAX := 3.0           ## CHOSEN  rad/s
const SPIN_TAU := 0.30          ## CHOSEN  s
## balance and steps (a linear inverted pendulum with a capture point, the textbook model of standing; CHOSEN sizes)
const COP_FWD := 0.10           ## MEASURED  the ankle to the ball of the foot, less a margin (m)
const COP_SIDE := 0.045         ## CHOSEN
const STEP_TRIGGER := 0.03      ## CHOSEN  the capture point this far out of the feet: a step
const STEP_S := Vector2(0.30, 0.19)   ## CHOSEN  a step's time at 0.3 and at 2 m/s
const STEP_REACH := 0.62        ## CHOSEN  the longest step from the hips (m; legs 0.88 m)
const STEP_REACH_0 := 0.22      ## CHOSEN  ... at rest, and for each m/s of the hips up to it
const STEP_REACH_V := 0.13      ## CHOSEN
const RUN_BRAKE := 1.2          ## CHOSEN  1/s: the feet brake a run or a hard shove
const TRAIL_M := 0.52            ## CHOSEN  a planted foot this far behind the hips comes off the ground
const TRAIL_RUN_M := 0.36        ## CHOSEN  ... at a run
const STEP_LIFT := 0.09         ## CHOSEN
const STEP_OVER := 0.05         ## CHOSEN  past the capture point
const STANCE_HALF := 0.10       ## MEASURED  half the feet's distance in the idle clip (m)
const RUN_STEPS := 4            ## CHOSEN  more steps for a ped hit at a run (its stride goes on)
const TOPPLE_M := 0.50          ## CHOSEN  the hips this far off the feet: falling
## muscles: the share of the gap to the wanted pose closed a step (72 Hz), and the time constant it aims for
const LEG_K := 0.62             ## CHOSEN  legs follow their steps
const LEG_TAU := 0.045          ## CHOSEN
const UP_K := 0.30              ## CHOSEN  spine, arms, neck at full strength (x 1 - looseness)
const UP_TAU := 0.12            ## CHOSEN
const SPINE_K := 2.2            ## CHOSEN  the back and the neck are stronger than the arms
const CLIP_SPINE := 0.4         ## CHOSEN  how much of the stagger clip's own bend the back takes (its folds and the wound's add up)
const LOST_LEAN := 0.45         ## CHOSEN  head over hips, up part: under this backward (63 deg) the balance is lost
const CARRY_SPINE := 0.75       ## CHOSEN  the share of its weight's way the back / the arms hold (a step)
const CARRY_ARM := 0.25         ## CHOSEN
const REACH_K := 0.42           ## CHOSEN  the arm going to the wound
const REACH_TAU := 0.10         ## CHOSEN
const REACH_HOLD_S := 0.7       ## CHOSEN  the wound is held this long after the ped is steady
const HAND_LEN := 0.09          ## MEASURED  wrist to palm (m)
const GUT_BEND := 0.50          ## CHOSEN  rad the back bends over a gut wound
const CHEST_BEND := 0.22        ## CHOSEN
const LEG_BEND := 0.50          ## CHOSEN  over a thigh wound
const CROUCH := 0.045           ## CHOSEN  the hips sink while it fights for balance (m)
const KNEEL_H := 0.50           ## MEASURED  the hips' height kneeling on one knee (thigh 0.44 m)
const KNEEL_S := Vector2(0.9, 1.7)    ## CHOSEN
## dying
const HOLD_S := Vector2(0.15, 0.55)   ## CHOSEN in LAST_STAND_S  the legs' last hold after a body shot
const LEGS_FADE_S := 0.55       ## CHOSEN  the legs' strength to nothing
const FALL_MUSCLE := 0.34       ## CHOSEN  the body's strength as it falls (x 1.3 - looseness4Fall)
const LIMP_S := Vector2(0.9, 1.5)     ## CHOSEN  from the balance's end to no muscle at all
const BRACE_K := 0.30           ## CHOSEN  the arms put out against a fall (CatchFall: INFERRED)
const FALL_PUSH := 1.7          ## CHOSEN  m/s the chest goes over with, along the shot
const LEGS_GONE := 0.85         ## CHOSEN  a dying ped's legs under this share of their strength: it falls
const FALL_LEGS := 2.2          ## CHOSEN  the legs' share of FALL_MUSCLE for the first FALL_LEGS_S: it topples rather than squats
const FALL_LEGS_S := 0.35       ## CHOSEN
const TIP_ACC := 7.0            ## CHOSEN  m/s2, a falling body that would stay on its knees goes over
const LEG_RUN_FALL := 2.0       ## CHOSEN  m/s: shot in the leg faster than this, it goes down
const HEAD_LIMP_S := 0.06       ## CHOSEN  a head shot: no muscle after this
## (round 2) a dead body at rest: it is let go of as soon as its motion is over, not after a second of twitching
const REST_FROM_S := 0.25       ## CHOSEN  down this long (hips, chest and every part low): its sliding and rolling are damped
const DROP_LOOK_M := 12.0       ## CHOSEN  how far down a falling body's ground is looked for
const HUNG_V := 0.4             ## CHOSEN  m/s: a living one that hangs over a fence or a rail, slower than this ...
const HUNG_S := 6.0             ## CHOSEN  ... or that has been falling for this long without coming down, gets up
const PROPPED_S := 1.9          ## CHOSEN  a body still propped up after this long rests as it is
const REST_H := 0.32            ## CHOSEN  m, the hips and the chest under this: down
const REST_DAMP := 10.0          ## CHOSEN  1/s, the bodies' damping then (what still falls does so at 1 m/s)
const REST_DAMP_W := 16.0        ## CHOSEN  1/s, of their turning
const REST_STEP_S := 0.15       ## CHOSEN  ... and that much again each time this long goes by (3 times): hands and feet rattle
const REST_V := 0.32            ## CHOSEN  m/s, every joint under this
const REST_S := 0.23            ## CHOSEN  s, for this long
## getting back
const SETTLE_POSE_S := 0.55     ## CHOSEN  the muscles bring the body to the standing clip before it takes over
const STAND_BLEND_S := 0.30     ## CHOSEN  the simulation's share fades over this

# --- round 2, against the real game (`real` = shot_react_real.gd's source, 12-24) -----------------------------------
## a death as the game's own clip with its root motion (CombatDeath / death_motion.gd)
const CLIP_FALL_S := 0.75       ## MEASURED  real: from the shot until the body has landed and slides no more (chest / rifle)
const CLIP_EXTRA_M := 0.20      ## MEASURED  real: the chest ends this much further back (1.55 m) than the clip's own way takes it
const CLIP_EXTRA_BIG_M := 0.60  ## MEASURED  ... and from a shotgun (2.12 m)
const CLIP_RUN_V := 2.0         ## CHOSEN  m/s: faster than this it falls the way it ran
const CLIP_RUN_M := 0.62        ## MEASURED  real, chest / rifle / run: it lies 2.3 m on at 3.7 m/s: so much for each m/s, braking evenly
const CLIP_RUN_RATE := 1.3      ## MEASURED  ... and is down after 0.58 s, the clip's 0.8
const CLIP_TURN_MAX := 0.8      ## CHOSEN  rad, the body turned into the shot's line at most
const CLIP_TURN_S := 0.25       ## CHOSEN
const CLIP_SLOPE := 0.20         ## CHOSEN  m a metre: steeper than this where it would fall: a ragdoll
const CLIP_EVEN_M := 0.07       ## CHOSEN  m, or a step or bump of this
## who goes down (MEASURED, real: shots that felled the ped of those fired; `n` in brackets) and when the fall begins (s after
## the hit; the hips are under 0.6 m 0.3 s later). "light": a pistol's round; "heavy": a rifle, a shotgun, a sniper ...
## [share standing or walking, share running, share fighting, earliest, latest]
const DOWN := {
	"head/light":  [1.0, 1.0, 1.0, 0.0, 0.0],      ## (3 of 3)
	"head/heavy":  [1.0, 1.0, 1.0, 0.0, 0.0],      ## INFERRED from the pistol's
	"torso/light": [0.33, 1.0, 0.0, 0.40, 0.95],   ## (5 of 15 standing or walking; 3 of 3 running; 0 of 3 fighting)
	"torso/heavy": [0.89, 1.0, 0.67, 0.0, 0.0],    ## (8 of 9; running INFERRED; 2 of 3 fighting)
	"torso/shotgun": [1.0, 1.0, 1.0, 0.0, 0.0],    ## (9 of 9)
	"arm/light":   [0.67, 1.0, 0.33, 0.35, 0.45],  ## (2 of 3; running and fighting INFERRED)
	"arm/heavy":   [0.8, 1.0, 0.5, 0.2, 0.4],      ## INFERRED
	"leg/light":   [1.0, 1.0, 1.0, 0.55, 0.70],    ## (6 of 6; 3 of 3 fighting)
	"leg/heavy":   [0.67, 1.0, 1.0, 0.45, 0.60],   ## (2 of 3)
}
## The user's rule (12-25): a pistol's round that does not kill puts nobody down, wherever it hits; they stagger and stay on their
## feet. The shares above are what the logged game did; for a living one hit by a pistol they now say who staggers HARD
## instead: further, for longer.
const STAYS_UP := ["GROUP_PISTOL"]
const HARD_BRAKE_S := {"torso": 0.36, "leg": 0.28, "arm": 0.30}   ## CHOSEN  the hips brake over this (else BRAKE_S): 2 or 3 steps
const HARD_STAY_S := Vector2(1.35, 1.75) ## CHOSEN  ... and it has its own behaviour back after this
## who is still on its feet: the hips take this speed and brake over BRAKE_S (MEASURED, real: chest / pistol 10, 18, 25, 32, 41,
## 46, 49 cm back after 0.05, 0.1, 0.15, 0.2, 0.3, 0.4, 0.5 s; leg / pistol 14, 26, 33, 39, 51, 60, 65)
const KICK_V := {"torso": 2.2, "leg": 2.9, "arm": 1.6}
const BRAKE_S := 0.21
const BRAKE_RUN_S := 0.9         ## INFERRED from chest / pistol / run
const LEG_BACK_M := 0.55         ## MEASURED  real: the shot leg's foot is 0.5 m back after 0.2 s
const LEG_BACK_S := 0.22         ## MEASURED
const LEG_BACK_V := 3.0          ## MEASURED  real: the knee is 33 cm back after 0.11 s
const LEG_UP_V := 1.3            ## MEASURED  ... and off the ground by then (4 cm, 9 cm after 0.2 s)
const STAY_CALM_S := 0.28        ## CHOSEN  the last of it: the arms come to the standing pose, so nothing jumps
const LEG_PITCH := 0.55          ## MEASURED  real: rad the trunk goes forward over it, there after 0.15 s
const FIGHT_SETTLE_S := 0.95     ## MEASURED  real: a fighter's ragdoll ends after 0.83 .. 0.96 s, then it steps back
const DOWN_RUN_S := Vector2(0.0, 0.40)   ## MEASURED  real, chest / pistol / run: under 0.6 m at 0.25, 0.72, 0.72 s
const DOWN_LEG_KILL_S := Vector2(0.55, 0.62)  ## MEASURED  real, leg / pistol / dead: under 0.6 m at 0.87 s, down at 1.04
const DOWN_FIGHT_LEG_S := Vector2(0.8, 1.5)   ## MEASURED  real, leg / pistol / fight: 1.06, 1.69, 1.96 s
const STAY_S := Vector2(0.80, 1.05)      ## MEASURED  real: who stays up has its own behaviour back after 0.86 .. 1.11 s
const FIGHT_BACK_S := Vector2(1.85, 2.0) ## MEASURED  real: a fighter who stays up aims again at 2.2 .. 2.3 s (less the blend)
const LIE_RUN := 0.7                     ## MEASURED  ... of a runner 0.56, 0.61, 0.75 s
const LIE_S := Vector2(0.65, 1.10)       ## MEASURED  real: from the hips under 0.35 m to the get-up: 0.65 .. 1.3 s, most 0.8 .. 0.9
const GETUP_S := 1.45                    ## MEASURED  real: the get-up's length, 1.3 .. 1.5 s in 25 of 28
## the part of get_up@standard's clips from sitting up to nearly upright (s): played in GETUP_S. INFERRED: the game takes
## its get_up@directional clips here, which are not exported for the population
const GETUP_FROM := [["back", 1.0], ["back", 2.5], ["front", 0.45]]   ## clip, start: from its back, from its knees (the hips up already), from its front
const GETUP_TO := {"back": 3.35, "front": 3.5}   ## (round 3: the front clip's root is 0.54 m off the ped's place at 2.75, 0.04 at 3.5)
## the fall: the hips' speed the shot gives (m/s, along it), for the ped's own mass; shares by body
const THROW_V := {"light": 1.20, "heavy": 1.05, "shotgun": 2.5, "head": 1.10}   ## MEASURED  real, the hips' speed 0.05 .. 0.5 s
const THROW_KILL := 1.12         ## MEASURED  ... a lethal one's against a living one's
const THROW_SHARE := {"pelvis": 1.0, "spine": 1.05, "chest": 1.15, "neck": 0.75, "head": 0.55, "clav": 0.9, "uarm": 0.65, "farm": 0.35, "hand": 0.2,
	"thigh": 0.8, "calf": 0.3, "foot": 0.0}   ## INFERRED from the bones' first 0.1 s: the head, the hands and the feet lag
const THROW_HOLD_G := {"light": 0.40, "heavy": 0.35, "shotgun": 0.0, "head": 0.2}   ## MEASURED  real: the share of its weight the legs still carry as it goes
const THROW_HOLD_GUT := 0.35     ## MEASURED  real: hit in the belly the hips are under 0.6 m after 0.48 / 0.51 s, in the chest 0.45 / 0.28
const THROW_HEAD_ARMS := {"uarm": 0.9, "farm": 0.8, "hand": 0.75}   ## INFERRED from head / pistol: the hands stay by the hips
const THROW_FEET_UP := 2.0       ## MEASURED  real, shotgun: the feet leave the ground by 10 .. 20 cm in 0.15 s
const THROW_LEG_K_BIG := 0.50    ## CHOSEN  ... the knees drawn in (real: 88 degrees)
const REACH_SHORT := 0.20        ## MEASURED  real: 25 .. 36 cm from a chest or belly wound at the nearest, a fighter's 17 from the thigh
const THROW_LEG_K := 0.12        ## CHOSEN  the legs fold loosely ...
const THROW_KNEE := 1.2          ## MEASURED  ... to about this much at the knee (real: 70 .. 105 degrees)
const THROW_TORSO_K := 0.45      ## CHOSEN  the back stays firm until it lands (real: it does not fold)
const THROW_CURL := 0.10         ## CHOSEN  rad a joint, the back and neck curled forward (real: the chin comes down)
const FRONT_TOPPLE := 2.8        ## CHOSEN  m/s at the head, falling onto the front (not measured in the game: shots from behind)
const THROW_ARMS_S := 0.45       ## MEASURED  real: the hands stay behind and rise towards the shooter for this long
const THROW_ARMS_K := 0.22       ## CHOSEN
static var death_mode := OS.get_environment("QC_SR_DEATH")   ## "clip" / "rag": every death so (comparisons)
## The parts whose death the clip is closest for.
static func clip_death(part: String, speed: float) -> bool:
	if death_mode != "":
		return death_mode == "clip"
	return speed <= CLIP_RUN_V and not ("HEAD" in part or "NECK" in part or "THIGH" in part or "SHIN" in part or "FOOT" in part or "CALF" in part)

## The set of a weapon record (WeaponData.get_info).
static func set_of(info: Dictionary) -> Dictionary:
	return named_set(GROUP_SET.get(str(info.get("group", "")), "normal"))

static func named_set(key: String) -> Dictionary:
	ensure()
	return SETS[key]

static func is_shotgun(s: Dictionary) -> bool:
	return is_same(s, named_set("shotgun"))

static func is_rapid(info: Dictionary) -> bool:
	return str(info.get("group", "")) in ["GROUP_SMG", "GROUP_RIFLE", "GROUP_MG"]
