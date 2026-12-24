class_name PlayerFall
extends RefCounted
## Free fall and the parachute (the cheats round: the skyfall cheat puts the player 500 m over the ground with a
## parachute; the parachute cheat gives one). The game's skydive and parachute tasks are code (CTaskParachute, not
## public), so the motion is INFERRED (FORMATS "Cheats round"):
##
## * free fall: falling faster than ENTER_SPEED with no floor under the rig; the fall is held at TERMINAL_SPEED and the
##   stick glides the body over the ground at up to GLIDE_SPEED (the skydive's tracking);
## * the parachute: with one carried (GADGET_PARACHUTE: PlayerAbilities.has_parachute) the jump control (VR: the left
##   stick click; desktop: Space) opens it in free fall: the descent eases to CANOPY_SINK, the canopy flies forward at
##   CANOPY_SPEED and the stick turns it (CANOPY_TURN deg/s); landing takes it off (one use, as the game's).
## No canopy model and no skydive / parachute clips yet (open: the gadget's prop and the skydive clip sets are not
## exported). The view is not tilted or rolled by either (VR comfort: the rig only translates).

const ENTER_SPEED := 12.0      ## m/s down: a fall this fast is a free fall
const TERMINAL_SPEED := 54.0   ## m/s: the free fall's terminal speed
const GLIDE_SPEED := 12.0      ## m/s over the ground in free fall at full stick
const CANOPY_SINK := 4.5       ## m/s down under the open canopy
const CANOPY_SPEED := 9.0      ## m/s forward under the canopy
const CANOPY_TURN := 45.0      ## deg/s at full stick
const OPEN_S := 1.2            ## the canopy opens over this long (the sink eases from the fall's speed)

enum State { NONE, FREE_FALL, CANOPY }
var state := State.NONE
var deploy_queued := false
var _open_t := 0.0
var _heading := 0.0

func active() -> bool:
	return state != State.NONE

## The jump control while falling: open the parachute (when carried).
func deploy() -> void:
	if state == State.FREE_FALL and PlayerAbilities.has_parachute:
		deploy_queued = true

## Per physics tick before gravity: true while it moves the rig horizontally.
func step(p: CharacterBody3D, delta: float, dir: Vector3) -> bool:
	if p.is_on_floor() or p.get("seated") == true:
		return false
	if state == State.NONE and p.velocity.y < -ENTER_SPEED:
		state = State.FREE_FALL
		var f: Vector3 = p.call("look_forward")
		_heading = atan2(-f.x, -f.z)
	match state:
		State.FREE_FALL:
			if deploy_queued:
				deploy_queued = false
				state = State.CANOPY
				_open_t = 0.0
				PlayerAbilities.has_parachute = false   # one use
				return true
			var want := dir * GLIDE_SPEED
			var k := 1.0 - exp(-1.5 * delta)
			p.velocity.x = lerpf(p.velocity.x, want.x, k)
			p.velocity.z = lerpf(p.velocity.z, want.z, k)
			return true
		State.CANOPY:
			_open_t += delta
			# the stick's sideways push turns the canopy; it flies on along its heading
			var right: Vector3 = (p.call("look_forward") as Vector3).cross(Vector3.UP)
			var side := dir.dot(right)
			_heading -= deg_to_rad(CANOPY_TURN) * side * delta
			var fwd := Vector3(-sin(_heading), 0.0, -cos(_heading))
			p.velocity.x = fwd.x * CANOPY_SPEED
			p.velocity.z = fwd.z * CANOPY_SPEED
			return true
	return false

## After gravity: the fall's speed limits.
func limit(p: CharacterBody3D) -> void:
	match state:
		State.FREE_FALL:
			p.velocity.y = maxf(p.velocity.y, -TERMINAL_SPEED)
		State.CANOPY:
			var sink := lerpf(TERMINAL_SPEED, CANOPY_SINK, clampf(_open_t / OPEN_S, 0.0, 1.0))
			p.velocity.y = maxf(p.velocity.y, -sink)

func landed(_p: CharacterBody3D) -> void:
	state = State.NONE
	deploy_queued = false
