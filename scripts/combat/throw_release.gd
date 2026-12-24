class_name ThrowRelease
extends RefCounted
## The VR throw (PlayerWeapons): the hand's release velocity and its mapping to the game's LaunchSpeed.
## VR-forced (the player swings a controller, not GTA's throw anim): the hand speed of a natural overarm VR throw
## at release that gets the game's LaunchSpeed (25 m/s on the grenade, molotov, sticky and smoke grenade: ~45 m on
## flat ground at the game's 0.5 VerticalLaunchAdjustment, its usual throw); slower swings scale down linearly.
## FITTED: Quest controller overarm throws measure 6-9 m/s at release, gentle lobs 2-4 m/s. Before (round 1): hand
## speed x 1.3 averaged over 8 frames, the wind-up included: a 7 m/s throw left at ~6 m/s and landed ~5 m away.

const FULL_THROW_HAND_SPEED := 7.0
const WINDOW_S := 0.12   ## the release velocity: the fastest 2-frame stretch within this of the release

## The hand's velocity at release from [[time s, position], ...] (oldest first): the fastest 2-frame stretch in the
## last `window` seconds (a throw slows as the trigger opens; single-frame differences jitter with tracking noise).
static func hand_velocity(hist: Array, window := WINDOW_S) -> Vector3:
	var best := Vector3.ZERO
	if hist.size() < 2:
		return best
	var t_end := float(hist[hist.size() - 1][0])
	for i in range(2, hist.size()):
		var a: Array = hist[i - 2]
		var b: Array = hist[i]
		if float(b[0]) < t_end - window:
			continue
		var dt := float(b[0]) - float(a[0])
		if dt <= 1e-4:
			continue
		var v := ((b[1] as Vector3) - (a[1] as Vector3)) / dt
		if v.length() > best.length():
			best = v
	if best == Vector3.ZERO:
		var a: Array = hist[0]
		var b: Array = hist[hist.size() - 1]
		best = ((b[1] as Vector3) - (a[1] as Vector3)) / maxf(1e-3, float(b[0]) - float(a[0]))
	return best

## The projectile's velocity for a release: the hand's velocity x LaunchSpeed / FULL_THROW_HAND_SPEED, capped there.
static func launch(hist: Array, launch_speed: float) -> Vector3:
	var cap := maxf(1.0, launch_speed)
	return (hand_velocity(hist) * (cap / FULL_THROW_HAND_SPEED)).limit_length(cap)
