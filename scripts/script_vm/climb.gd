extends RefCounted
## Climbing and vaulting with the game's own clips (move_climb: gamedata/anims, exported by
## converter export_mission.export_clips), for script peds (TASK_CLIMB) and the player (jump at an
## obstacle).
##
## The clip names carry the obstacle height they were authored for (standclimbup_<cm>, standvault_<cm>);
## their mover starts at the root (1.0 m) and ends on top of the obstacle (1.0 + cm / 100). The climb
## picks, as the game's clip sets are laid out:
##   height <= VAULT_MAX: standvault_20 / _80 (nearest), then standvault_exit (down the far side);
##   higher: the standclimbup clip of 80 / 140 / 180 / 220 / 295 cm (the nearest at or above), then
##           clamberpose_fall (from the clamber pose on top, authored at 1.8 m) down the far side.
## Each clip's vertical mover is scaled to the measured height (the game blends between its height
## variants; the scale stands in for that blend), and the far side lands at the start's ground level.
##
## The obstacle height comes from a physics probe when the world has collision (probe_height); without
## one (headless runs, or no collision there) DEFAULT_HEIGHT is used and the gap is recorded.

const DICT := "move_climb"
const VAULT_MAX := 1.1          ## m: up to here the ped vaults instead of climbing up and over
const DEFAULT_HEIGHT := 1.8     ## m: the clamber pose's own height (no probe)
## the climb-up clip per authored height (cm); 140 / 180 come as _high / _low hand variants: _high is the
## host's pick (which the game uses depends on the obstacle's edge, not probed here)
const UP := {80: "standclimbup_80", 140: "standclimbup_140_high", 180: "standclimbup_180_high", 220: "standclimbup_220",
	295: "standclimbup_295_low"}
const FALL_TOP := 1.8           ## m: clamberpose_fall starts on top of an obstacle this high
const REACH := 1.2              ## m ahead the probe looks for an obstacle
const MAX_HEIGHT := 3.0         ## m: above this it is a wall, not a climb

## The clips for an obstacle of height h: [[clip, vertical scale], ...].
static func plan(h: float) -> Array:
	if h <= VAULT_MAX:
		var v := 20 if absf(h - 0.2) < absf(h - 0.8) else 80
		return [["standvault_%d" % v, h / (v / 100.0)], ["standvault_exit", h / (v / 100.0)]]
	var cm := 295
	for c in UP:
		if c / 100.0 >= h - 0.05:
			cm = c
			break
	return [[UP[cm], h / (cm / 100.0)], ["clamberpose_fall", h / FALL_TOP]]

static func available() -> bool:
	return ClipDicts.has_clip(DICT, "standclimbup_180_high") and ClipDicts.has_clip(DICT, "clamberpose_fall")

static func duration(steps: Array) -> float:
	var t := 0.0
	for s in steps:
		t += ClipDicts.clip_length(DICT, s[0])
	return t

## The root offset (ped-local: x right, y up, -z forward, from the start's root) and the clip playing at
## time t of the climb: {"offset": Vector3, "clip": name, "t": clip time}.
static func sample(steps: Array, t: float) -> Dictionary:
	var base := Vector3.ZERO
	for s in steps:
		var l := ClipDicts.clip_length(DICT, s[0])
		var m0 := ClipDicts.mover(DICT, s[0], 0.0).origin
		var tt := minf(t, l)
		var m := ClipDicts.mover(DICT, s[0], tt).origin - m0
		m.y *= float(s[1])
		if t <= l:
			return {"offset": base + m, "clip": s[0], "t": tt}
		base += m
		t -= l
	var last: Array = steps[steps.size() - 1]
	return {"offset": Vector3(base.x, 0.0, base.z), "clip": last[0], "t": ClipDicts.clip_length(DICT, last[0]), "done": true}

## The height of an obstacle within REACH ahead of a root (Godot space) facing `fwd`, by physics rays;
## -1 when there is none (or no physics space), 0 when the way is clear.
static func probe_height(n: Node3D, root: Vector3, fwd: Vector3) -> float:
	if n == null or not n.is_inside_tree():
		return -1.0
	var space := n.get_world_3d().direct_space_state
	if space == null:
		return -1.0
	var feet := root - Vector3(0, 1.0, 0)
	var top := -1.0
	var y := 0.1
	while y <= MAX_HEIGHT + 0.1:
		var q := PhysicsRayQueryParameters3D.create(feet + Vector3(0, y, 0), feet + Vector3(0, y, 0) + fwd * REACH)
		if not space.intersect_ray(q).is_empty():
			top = y
		elif top >= 0.0:
			break
		y += 0.1
	if top < 0.0:
		return 0.0
	return top + 0.1 if top + 0.1 <= MAX_HEIGHT else -1.0
